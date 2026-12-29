/* Whole things written from the running world.
 *
 * A save visits every tile, everything on it, everything inside that and every
 * datum their fields lead to. In the game's own code each of those costs a few
 * hundred steps, which was nearly all the time a built-up land took to save,
 * although hardly any of them needs a decision of the game. Here one call
 * writes a thing with all it leads to, numbered and in the order the game
 * would have used (/map_storage/proc/export_saved_entry).
 *
 * The game says once per type how its things are saved and keeps what only it
 * can do: people and animals, a few types with rules of their own, and values
 * with a meaning of their own (areas, appearances, things on another level).
 *
 *   savestream_things(id, storage, level or null)
 *        -> 1: starts a level. The level's number when the world has others too.
 *   savestream_ground(id, z, y, x, last x, type, area, templates)
 *        -> list(x, why, template, count, template, count...): the tiles from x on that hold only ground, up to the
 *           x returned. Template 0: as the type and area given have it, nothing changed; else the number the game
 *           gave (null for templates: every tile that is not 0 stops). why it stopped there: 0: the row's end,
 *           1: the tile has to be written whole, 2: the game decides.
 *        -> list("type" or "flags"...) as savestream_export; -1 as there
 *   savestream_template(number) -> 1 when the tile savestream_ground() last left to the game was ground: its like
 *           have this number from now on
 *   savestream_type(thing, table, kind, names, extras, lists)
 *        -> 1: how things of the thing's type are saved. kind: the THING_ bits.
 *           names: the fields a THING_LISTED type saves. extras: field, field to add when the first
 *           is set, by turns; null for the second: the thing says itself. lists: null, or name and
 *           default by turns for the lists left out at their default.
 *   savestream_export(id, thing, entry, pins, pins.len, list pins, list pins.len, depth)
 *        -> list(things, lists, owners, put off, left over) when the thing was written:
 *           things: the entries made, from pins.len + 1 on (entry, when the caller gave one, is not among them)
 *           lists: the lists numbered from list pins.len + 1 on
 *           owners: entry, entry of what holds it, by turns
 *           put off: thing, entry by turns, reserved and still to be written
 *           left over: list(entry, thing, contents or null, field...) for every entry with fields only the
 *           game can write; contents: the entries inside it, for the game to write after them
 *        -> list("type", thing), list("flags", thing, field...) or list("lists", thing): nothing was written;
 *           the game has to describe the thing's type, or those fields, and ask again
 *        -> 0: nothing was written and the game has to do it; -1: a proc of the thing failed */

#define THING_GAME 1    /* only the game can write it */
#define THING_NEVER 2   /* never saved */
#define THING_LISTED 4  /* saves the fields listed, others the fields that changed */
#define THING_OBJ 8     /* an /obj: saved with what holds it */
#define THING_MOVABLE 16
#define THING_ATOM 32   /* holds contents */
#define THING_ASKS 64   /* get_saved_vars() of the thing names its fields */
#define THING_LISTS 128 /* some lists are left out at their default, once the game has said which */

#define B_TURF 0x01
#define B_OBJ 0x02
#define B_MOB 0x03
#define THINGS_DEFER 24 /* PERSISTENCE_EXPORT_DEFER_DEPTH */

typedef struct { u4c name; char *text; size_t n; } default_list_t;
typedef struct {
	uint64_t type;
	u4c table, kind, *names, name_count, *extras, extra_count, list_count;
	int lists_known;
	default_list_t lists[8];
} thing_type_t;
static thing_type_t *thing_types; static u4c thing_type_count, thing_type_cap;

/* Numbers by thing, list or type. */
typedef struct { uint64_t key; u4c id; } place_t;
typedef struct { place_t *p; u4c mask, n; } places_t;
static uint64_t value_key(const bval *v) { return ((uint64_t)v->type << 32) | (v->data.ref & 0xffffffffu); }
static u4c place_of(const places_t *t, uint64_t key) { return (u4c)((key * 0x9E3779B97F4A7C15ull) >> 32) & t->mask; }
static u4c places_get(const places_t *t, uint64_t key) {
	if (!t->n) return 0;
	for (u4c i = place_of(t, key);; i = (i + 1) & t->mask) {
		if (!t->p[i].key) return 0;
		if (t->p[i].key == key) return t->p[i].id;
	}
}
static int places_put(places_t *t, uint64_t key, u4c id) {
	if (!t->p || (t->n + 1) * 2 > t->mask) {
		places_t wide; wide.mask = t->p ? t->mask * 2 + 1 : 4095; wide.n = 0;
		wide.p = calloc((size_t)wide.mask + 1, sizeof *wide.p);
		if (!wide.p) return 0;
		for (u4c i = 0; t->p && i <= t->mask; i++) if (t->p[i].key) places_put(&wide, t->p[i].key, t->p[i].id);
		free(t->p); *t = wide;
	}
	u4c i = place_of(t, key);
	while (t->p[i].key && t->p[i].key != key) i = (i + 1) & t->mask;
	if (!t->p[i].key) t->n++;
	t->p[i].key = key; t->p[i].id = id;
	return 1;
}
static void places_remove(places_t *t, uint64_t key) {
	if (!t->n) return;
	u4c i = place_of(t, key);
	while (t->p[i].key != key) { if (!t->p[i].key) return; i = (i + 1) & t->mask; }
	t->n--;
	/* Move up whatever was pushed past the gap. */
	for (u4c k = (i + 1) & t->mask; t->p[k].key; k = (k + 1) & t->mask) {
		u4c home = place_of(t, t->p[k].key);
		if (((k - home) & t->mask) < ((k - i) & t->mask)) continue;
		t->p[i] = t->p[k]; i = k;
	}
	t->p[i].key = 0;
}
static void places_clear(places_t *t) { free(t->p); memset(t, 0, sizeof *t); }

/* A growing row of the game's values. */
typedef struct { bval *v; u4c n, cap; } row_t;
static int row_add(row_t *r, bval v) {
	if (r->n == r->cap) {
		u4c cap = r->cap ? r->cap * 2 : 256;
		bval *p = realloc(r->v, cap * sizeof *p);
		if (!p) return 0;
		r->v = p; r->cap = cap;
	}
	r->v[r->n++] = v;
	return 1;
}
static void hold(const bval *v) { if (v->type != B_NUM && v->type != B_NULL) eng.incref(v); }
static void row_drop(row_t *r, u4c from) { while (r->n > from) drop(&r->v[--r->n]); }
static bval row_list(const bval *v, u4c n) {
	bval out;
	if (!eng.new_list(&out)) return null_value();
	if (n) eng.write_list(&out, v, n);
	return out;
}

enum { ON = 0, ASK_TYPE, ASK_FLAGS, ASK_LISTS, DECLINED, FAILED };
#define STOPPED -1L
#define LATER -2L /* only the game can write it */
static struct {
	text_t *b;
	places_t types, things, lists;
	bval storage, pins, asked;
	float level; int levels;       /* its number, and whether there are others */
	u4c entries, list_count;       /* numbers given out */
	u4c known_entries, depth;      /* entries the game knew when the call began */
	int stop;
	row_t made, made_lists, owners, later, left, held, asks, flags;
} walk;
/* asks: while a thing is written, the entries inside it, then the names of its fields. flags: the fields asked about.
 * held: field's place in its table and value, by turns, of what a thing's plain fields leave.
 * left: rows of the fields left over, each: entry, thing, count of contents or -1, contents, count of fields, fields */

static struct {
	u4c type, contents, should_save, load_contents, load_datums, reagents, persistent_id, loc, z, x, y, filters, transform, name, overlays, underlays, vis_contents;
	u4c before_save_context, get_saved_vars, runtime_var, export_frame;
} word;
static void things_forget(void) {
	for (u4c i = 0; i < thing_type_count; i++) {
		free(thing_types[i].names); free(thing_types[i].extras);
		for (u4c k = 0; k < thing_types[i].list_count; k++) free(thing_types[i].lists[k].text);
	}
	thing_type_count = 0;
	places_clear(&walk.types); places_clear(&walk.things); places_clear(&walk.lists);
	memset(&word, 0, sizeof word);
}
static void find_words(void) {
	if (word.type) return;
	struct { const char *text; u4c *to; } w[] = {
		{ "contents", &word.contents }, { "should_save", &word.should_save }, { "load_contents", &word.load_contents },
		{ "load_datums", &word.load_datums }, { "reagents", &word.reagents }, { "persistent_id", &word.persistent_id },
		{ "loc", &word.loc }, { "z", &word.z }, { "x", &word.x }, { "y", &word.y }, { "filters", &word.filters },
		{ "transform", &word.transform }, { "overlays", &word.overlays }, { "underlays", &word.underlays }, { "vis_contents", &word.vis_contents }, { "name", &word.name }, { "before_save_context", &word.before_save_context },
		{ "get_saved_vars", &word.get_saved_vars }, { "persistence_runtime_var", &word.runtime_var }, { "persistence_export_frame", &word.export_frame }, { "type", &word.type },
	};
	for (size_t i = 0; i < sizeof w / sizeof *w; i++) *w[i].to = eng.add_str(w[i].text);
}
static long halt(int why) { walk.stop = why; return STOPPED; }
static long halt_about(int why, const bval *thing) {
	walk.stop = why; hold(thing); drop(&walk.asked); walk.asked = *thing;
	return STOPPED;
}
static int is_set(const bval *v) {
	return v->type == B_NUM ? v->data.num != 0 : v->type == B_STR ? eng.is_true(v) : v->type != B_NULL;
}
/* Whether a field is set; an unreadable one is not. */
static int field_set(const bval *a, u4c name) {
	bval x;
	if (!eng.read_var(a, name, &x)) return 0;
	int set = is_set(&x);
	drop(&x);
	return set;
}
static float field_num(const bval *a, u4c name) {
	bval x;
	if (!eng.read_var(a, name, &x)) return 0;
	float f = x.type == B_NUM ? x.data.num : 0;
	drop(&x);
	return f;
}
static thing_type_t *type_of(const bval *a) {
	bval t;
	if (!eng.read_var(a, word.type, &t)) return NULL;
	u4c i = places_get(&walk.types, value_key(&t));
	drop(&t);
	return i ? &thing_types[i - 1] : NULL;
}

/* The entry a thing already has. The game may have lost one it deleted since. */
static u4c entry_of(const bval *a) {
	u4c id = places_get(&walk.things, value_key(a));
	if (!id || id > walk.known_entries) return id;
	bval at = num_value((float)id), pin;
	if (!eng.read_index(&walk.pins, &at, &pin)) return 0;
	int same = same_value(&pin, a);
	drop(&pin);
	if (same) return id;
	places_remove(&walk.things, value_key(a));
	return 0;
}
/* Whether a movable stands on the level being saved. */
static int on_level(const bval *a) {
	if (!walk.levels) return 1;
	bval at = *a; hold(&at);
	for (int i = 0; i < 64 && (at.type == B_OBJ || at.type == B_MOB); i++) {
		bval up;
		int ok = eng.read_var(&at, word.loc, &up);
		drop(&at);
		if (!ok) return 0;
		at = up;
	}
	int here = at.type == B_TURF && field_num(&at, word.z) == walk.level;
	drop(&at);
	return here;
}

static void put_link(text_t *b, const char *kind, u4c id) {
	char h[40];
	text_str(b, "L2;S4:kind="); text_head(b, 'S', strlen(kind), ':'); text_str(b, kind);
	text_str(b, "S3:ref="); text_put(b, h, number_text(h, (float)id));
}
static void put_turf(text_t *b, const bval *t) {
	char h[120];
	int k = snprintf(h, sizeof h, "L4;S4:kind=S4:turfS1:x=F%.9g;S1:y=F%.9g;S1:z=F%.9g;", (double)field_num(t, word.x), (double)field_num(t, word.y), (double)field_num(t, word.z));
	text_put(b, h, (size_t)k);
}
static void put_entry_path(u4c id, const char *name, size_t n) {
	char h[60] = "/entries/";
	size_t k = 9 + digits(h + 9, (unsigned long)((id - 1) / 512));
	h[k++] = '/'; k += digits(h + k, (unsigned long)id);
	put_path(walk.b, h, k, name, n);
}

static long put_thing(const bval *a, int inside, u4c given);
static long put_list(const bval *l, int depth);

/* 1 when what a list holds can be written here, 0 when the game has to, or STOPPED. */
static long items_fit(const bval *items, u4c n, int depth) {
	for (u4c i = 0; i < n; i++) {
		const bval *x = &items[i];
		if (plain_type(x->type) || x->type == B_TURF) continue;
		if (x->type == B_LIST) {
			if (places_get(&walk.lists, value_key(x))) continue;
			if (depth > 8) return 0;
			u4c m = 0;
			bval *more = list_items(x, 1, &m);
			if (!more) return halt(FAILED);
			long fit = items_fit(more, m, depth + 1);
			drop_items(more, m);
			if (fit != 1) return fit;
			continue;
		}
		if (x->type != B_OBJ && x->type != B_MOB && x->type != B_DATUM) return 0;
		if (entry_of(x)) continue;
		thing_type_t *t = type_of(x);
		if (!t) return halt_about(ASK_TYPE, x);
		if (t->kind & THING_NEVER) continue;
		if (t->kind & THING_GAME) return 0;
		if (t->kind & THING_MOVABLE && !on_level(x)) return 0;
	}
	return 1;
}

/* A key or value of a list, in the envelope the game would write. */
static long put_item(text_t *b, const bval *x, int depth) {
	long id;
	if (plain_type(x->type)) { text_str(b, "L2;S4:kind=S5:valueS5:value"); if (x->type == B_NULL) { text_put(b, ".", 1); return 1; } text_put(b, "=", 1); return put_plain(b, x) ? 1 : halt(FAILED); }
	if (x->type == B_TURF) { put_turf(b, x); return 1; }
	if (x->type == B_LIST) { id = put_list(x, depth + 1); if (id > 0) put_link(b, "list", (u4c)id); }
	else { id = put_thing(x, 0, 0); if (id >= 0) put_link(b, "entry", (u4c)id); }
	return id < 0 ? (id == LATER ? halt(FAILED) : id) : 1;
}

/* The number of a list, written now if it is new; LATER when the game has to. */
static long put_list(const bval *l, int depth) {
	u4c id = places_get(&walk.lists, value_key(l)), n = 0;
	if (id) return (long)id;
	bval *items = list_items(l, 1, &n);
	if (!items) return halt(FAILED);
	long fit = depth ? 1 : items_fit(items, n, 0);
	if (fit != 1) { drop_items(items, n); return fit ? fit : LATER; }
	id = ++walk.list_count;
	hold(l);
	if (!places_put(&walk.lists, value_key(l), id) || !row_add(&walk.made_lists, *l)) { drop_items(items, n); return halt(FAILED); }
	char path[80]; int k = snprintf(path, sizeof path, "/lists/%lu", (unsigned long)id);
	int all_plain = 1;
	for (u4c i = 0; all_plain && i < n; i++) all_plain = plain_type(items[i].type);
	long done = 1;
	if (all_plain) {
		text_head(walk.b, 'W', (size_t)k, ':'); text_put(walk.b, path, (size_t)k);
		if (!put_scalar_items(walk.b, items, n)) done = halt(FAILED);
	} else {
		char h[120]; int m = snprintf(h, sizeof h, "W%d:%s/lengthF%.9g;", k + 7, path, (double)(n / 2));
		text_put(walk.b, h, (size_t)m);
		text_t key, value; memset(&key, 0, sizeof key); memset(&value, 0, sizeof value);
		bval none = null_value();
		for (u4c i = 0; done == 1 && i + 1 < n; i += 2) {
			int bare = items[i].type == B_NUM || items[i].type == B_NULL;
			key.n = value.n = 0;
			done = put_item(&key, &items[i], depth);
			if (done == 1) done = put_item(&value, bare ? &none : &items[i + 1], depth);
			if (done != 1) break;
			m = snprintf(h, sizeof h, "%s/%lu/key", path, (unsigned long)(i / 2 + 1));
			text_head(walk.b, 'W', (size_t)m, ':'); text_put(walk.b, h, (size_t)m); text_put(walk.b, key.p, key.n);
			m = snprintf(h, sizeof h, "%s/%lu/value", path, (unsigned long)(i / 2 + 1));
			text_head(walk.b, 'W', (size_t)m, ':'); text_put(walk.b, h, (size_t)m); text_put(walk.b, value.p, value.n);
			if (key.failed || value.failed) done = halt(FAILED);
		}
		free(key.p); free(value.p);
	}
	drop_items(items, n);
	return done == 1 ? (long)id : done;
}

/* A list the engine keeps itself, such as a thing's overlays, that holds nothing. */
static int is_empty_engine_list(const field_t *f, const bval *x) {
	if (f->name != word.overlays && f->name != word.underlays && f->name != word.vis_contents && f->name != word.filters) return 0;
	bval count = null_value();
	int empty = x->type != B_LIST && eng.length(x, &count) && count.type == B_NUM && count.data.num == 0;
	drop(&count);
	return empty;
}
static long put_empty_list(const bval *l) {
	u4c id = ++walk.list_count;
	hold(l);
	if (!row_add(&walk.made_lists, *l)) return halt(FAILED);
	char path[80]; int k = snprintf(path, sizeof path, "/lists/%lu", (unsigned long)id);
	text_head(walk.b, 'W', (size_t)k, ':'); text_put(walk.b, path, (size_t)k);
	return put_scalar_items(walk.b, NULL, 0) ? (long)id : halt(FAILED);
}

/* 1 when a list is the default the game gave for its field, 0 when not, or STOPPED. */
static long is_default_list(thing_type_t *t, const bval *a, const field_t *f, const bval *x) {
	static const char *const some[4] = { "attack_verb", "armor", "basematerials", "item_state_slots" };
	int may = 0;
	for (int i = 0; i < 4 && !may; i++) may = !strcmp(f->text, some[i]);
	if (!may) return 0;
	if (!t->lists_known) return halt_about(ASK_LISTS, a);
	for (u4c i = 0; i < t->list_count; i++) if (t->lists[i].name == f->name) {
		u4c n = 0;
		bval *items = list_items(x, 1, &n);
		if (!items) return halt(FAILED);
		text_t b; memset(&b, 0, sizeof b);
		long same = put_scalar_items(&b, items, n) && b.n == t->lists[i].n && !memcmp(b.p, t->lists[i].text, b.n);
		drop_items(items, n); free(b.p);
		return same;
	}
	return 0;
}

/* Whether the game says it never saves this field of this thing. */
static long game_drops(const bval *a, const field_t *f) {
	bval key = name_value(f->name), out = null_value();
	if (!eng.call_proc(a, word.runtime_var, &key, 1, &out)) return halt(FAILED);
	int drops = is_set(&out);
	drop(&out);
	return drops;
}

/* One field of a thing: written, kept in walk.held for after the plain ones, or left out. */
static long put_field(const table_t *t, u4c id, const field_t *f, const bval *x) {
	if (plain_type(x->type)) {
		if (f->flags & FIELD_NO_NULL && x->type == B_NULL) return 1;
		put_entry_path(id, f->text, f->text_len);
		return put_plain(walk.b, x) ? 1 : halt(FAILED);
	}
	hold(x);
	return row_add(&walk.held, num_value((float)(f - t->f))) && row_add(&walk.held, *x) ? 1 : halt(FAILED);
}

static long put_fields_of(const bval *a, u4c id, thing_type_t *t, u4c contents_from, int holds) {
	table_t *table = &tables[t->table - 1];
	u4c held_from = walk.held.n;
	bval x;
	put_entry_path(id, "type", 4);
	if (!eng.read_var(a, word.type, &x)) return halt(FAILED);
	int ok = put_type(walk.b, &x);
	drop(&x);
	if (!ok) return halt(FAILED);
	field_t *reagents = t->kind & THING_MOVABLE && field_set(a, word.load_datums) ? find_field(table, word.reagents) : NULL;
	if (reagents) {
		if (!eng.read_var(a, word.reagents, &x)) return halt(FAILED);
		if (x.type == B_NULL) reagents = NULL;
		drop(&x);
	}
	int asking = 0;
	long done = 1;
	if (t->kind & (THING_LISTED | THING_ASKS)) {
		u4c n = 0, from = walk.asks.n; /* the names, in the order the game would have them */
		int ask = (t->kind & THING_ASKS) != 0;
		for (u4c i = 0; !ask && i < t->extra_count; i += 2) if (t->extras[i] && !t->extras[i + 1]) ask = field_set(a, t->extras[i]);
		if (ask) {
			bval names = null_value();
			if (!eng.call_proc(a, word.get_saved_vars, NULL, 0, &names)) return halt(FAILED);
			bval *items = names.type == B_LIST ? list_items(&names, 0, &n) : NULL;
			drop(&names);
			if (!items) return halt(FAILED);
			for (u4c i = 0; i < n; i++) { if (items[i].type == B_STR) row_add(&walk.asks, name_value(items[i].data.ref)); }
			drop_items(items, n);
		} else {
			for (u4c i = 0; i < t->name_count; i++) row_add(&walk.asks, name_value(t->names[i]));
			for (u4c i = 0; i + 1 < t->extra_count; i += 2) {
				if (t->extras[i] && !field_set(a, t->extras[i])) continue;
				u4c k = from;
				while (k < walk.asks.n && walk.asks.v[k].data.ref != t->extras[i + 1]) k++;
				if (k == walk.asks.n) row_add(&walk.asks, name_value(t->extras[i + 1]));
			}
		}
		if (reagents) {
			u4c k = from;
			while (k < walk.asks.n && walk.asks.v[k].data.ref != word.reagents) k++;
			if (k == walk.asks.n) row_add(&walk.asks, name_value(word.reagents));
		}
		u4c end = walk.asks.n;
		for (u4c i = from; done == 1 && i < end; i++) {
			field_t *f = find_field(table, walk.asks.v[i].data.ref);
			if (!f || f->flags & FIELD_RUNTIME) continue;
			if (f->flags & FIELD_UNKNOWN) { if (!asking++) halt_about(ASK_FLAGS, a); row_add(&walk.flags, name_value(f->name)); continue; }
			if (asking) continue;
			if (f->flags & FIELD_ASK) { long drops = game_drops(a, f); if (drops) { if (drops < 0) done = drops; continue; } }
			if (!eng.read_var(a, f->name, &x)) { done = halt(FAILED); break; }
			if (!(f->flags & FIELD_DEFAULT && is_default(f, &x))) done = put_field(table, id, f, &x);
			drop(&x);
		}
		if (asking) return STOPPED;
		walk.asks.n = from;
	} else {
		field_t *name = find_field(table, word.name);
		if (name) {
			if (!eng.read_var(a, name->name, &x)) return halt(FAILED);
			done = put_field(table, id, name, &x);
			drop(&x);
		}
		for (u4c i = 0; done == 1 && i < table->n; i++) {
			field_t *f = &table->f[i];
			if (f->flags & FIELD_RUNTIME || f == name) continue;
			if (!eng.read_var(a, f->name, &x)) { done = halt(FAILED); break; }
			if (is_default(f, &x) && f != reagents) { drop(&x); continue; }
			if (f->flags & FIELD_UNKNOWN) {
				if (!asking++) halt_about(ASK_FLAGS, a);
				row_add(&walk.flags, name_value(f->name));
			} else if (!asking) {
				long drops = f->flags & FIELD_ASK ? game_drops(a, f) : 0;
				if (drops < 0) done = drops;
				else if (!drops) done = put_field(table, id, f, &x);
			}
			drop(&x);
		}
		if (asking) return STOPPED;
	}
	/* What the plain fields leave: lists, places and other things. */
	u4c end = walk.held.n, left = 0;
	for (u4c i = held_from; done == 1 && i < end; i += 2) {
		field_t *f = &table->f[(u4c)walk.held.v[i].data.num];
		bval v = walk.held.v[i + 1];
		text_t *b = walk.b;
		long to = LATER;
		if (v.type == B_LIST && f->name != word.filters) {
			if (f->flags & FIELD_NO_NULL) {
				u4c n = 0;
				eng.read_list(&v, NULL, &n);
				if (!n) continue;
			}
			if (t->kind & THING_LISTS) {
				long same = is_default_list(t, a, f, &v);
				if (same < 0) { done = same; break; }
				if (same) continue;
			}
			to = put_list(&v, 0);
			if (to > 0) { put_entry_path(id, f->text, f->text_len); put_link(b, "list", (u4c)to); }
		} else if (is_empty_engine_list(f, &v)) {
			if (f->flags & FIELD_NO_NULL) continue;
			to = put_empty_list(&v);
			if (to > 0) { put_entry_path(id, f->text, f->text_len); put_link(b, "list", (u4c)to); }
		} else if (v.type == B_TURF) {
			put_entry_path(id, f->text, f->text_len); put_turf(b, &v); to = 1;
		} else if ((v.type == B_DATUM && !(f->name == word.transform && t->kind & THING_LISTED)) || v.type == B_OBJ || v.type == B_MOB) {
			to = put_thing(&v, 0, 0);
			if (to >= 0) { put_entry_path(id, f->text, f->text_len); put_link(b, "entry", (u4c)to); }
		}
		if (to == STOPPED) done = to;
		else if (to == LATER) {
			/* Things it led to put their own rows into walk.left meanwhile: this one's fields wait at the front of its held ones. */
			walk.held.v[held_from + 2 * left++] = walk.held.v[i];
		}
	}
	if (done != 1) return done;
	u4c inside = walk.asks.n - contents_from;
	if (left) {
		hold(a);
		row_add(&walk.left, num_value((float)id)); row_add(&walk.left, *a);
		row_add(&walk.left, num_value(holds ? (float)inside : -1.0f));
		for (u4c i = 0; i < inside; i++) row_add(&walk.left, walk.asks.v[contents_from + i]);
		row_add(&walk.left, num_value((float)left));
		for (u4c i = 0; i < left; i++) { bval name = name_value(table->f[(u4c)walk.held.v[held_from + 2 * i].data.num].name); hold(&name); row_add(&walk.left, name); }
	} else if (holds) {
		put_entry_path(id, "content", 7);
		text_head(walk.b, 'L', (inside + 499) / 500, ';');
		for (u4c i = 0; i < inside; i += 500) {
			char *h = malloc(500 * 12); size_t n = 0;
			if (!h) return halt(FAILED);
			for (u4c k = i; k < inside && k < i + 500; k++) n += (size_t)sprintf(h + n, k > i ? "&%lu" : "%lu", (unsigned long)walk.asks.v[contents_from + k].data.num);
			text_head(walk.b, 'S', n, ':'); text_put(walk.b, h, n); text_put(walk.b, ".", 1);
			free(h);
		}
	}
	row_drop(&walk.held, held_from);
	return 1;
}

/* The entry of a thing, written now if it is new: 0 when it is not saved, LATER when the game has to write it. */
static long put_thing(const bval *a, int inside, u4c given) {
	u4c id = given ? 0 : entry_of(a);
	if (id) return (long)id;
	thing_type_t *t = type_of(a);
	if (!t) return halt_about(ASK_TYPE, a);
	if (t->kind & THING_NEVER) return 0;
	if (t->kind & THING_GAME) return LATER;
	if (!field_set(a, word.should_save)) return 0;
	if (t->kind & THING_MOVABLE && !on_level(a)) return LATER;
	if (given) id = given;
	else {
		id = ++walk.entries;
		hold(a);
		if (!places_put(&walk.things, value_key(a), id) || !row_add(&walk.made, *a)) return halt(FAILED);
		if (!inside && walk.depth >= THINGS_DEFER) {
			hold(a);
			return row_add(&walk.later, *a) && row_add(&walk.later, num_value((float)id)) ? (long)id : halt(FAILED);
		}
	}
	walk.depth++;
	if (t->kind & THING_MOVABLE) {
		bval args[2] = { walk.storage, null_value() }, out = null_value();
		/* an exception thrown in there ends as a null here: only a TRUE says that it ran to its end */
		int ran = eng.call_proc(a, word.before_save_context, args, 2, &out) && is_set(&out);
		drop(&out);
		if (!ran) return halt(FAILED);
	}
	/* walk.asks from here on: the entries inside this thing */
	u4c contents_from = walk.asks.n;
	int holds = t->kind & THING_ATOM && field_set(a, word.load_contents);
	if (holds) {
		bval all;
		u4c n = 0;
		if (!eng.read_var(a, word.contents, &all)) return halt(FAILED);
		bval *items = list_items(&all, 0, &n);
		drop(&all);
		if (!items) return halt(FAILED);
		long done = 1;
		for (u4c i = 0; i < n && done == 1; i++) if (items[i].type == B_MOB) done = halt(DECLINED);
		for (u4c i = 0; i < n && done == 1; i++) {
			if (items[i].type != B_OBJ) continue;
			u4c had = entry_of(&items[i]);
			thing_type_t *kind = type_of(&items[i]);
			if (!kind) { done = halt_about(ASK_TYPE, &items[i]); break; }
			if (!(kind->kind & THING_OBJ)) continue;
			/* Saved before what holds it: the game knows whether something else already does. */
			if (had && had <= walk.known_entries) { done = halt(DECLINED); break; }
			long child = put_thing(&items[i], 1, 0);
			if (child == LATER) done = halt(DECLINED);
			else if (child < 0) done = child;
			else if (child) {
				row_add(&walk.asks, num_value((float)child));
				row_add(&walk.owners, num_value((float)child)); row_add(&walk.owners, num_value((float)id));
			}
		}
		drop_items(items, n);
		if (done != 1) return done;
	}
	long done = put_fields_of(a, id, t, contents_from, holds);
	if (done != 1) return done;
	walk.asks.n = contents_from;
	walk.depth--;
	return (long)id;
}

/* Ground: a tile whose saved fields are plain values and that holds nothing to save. */
typedef struct { char *p; size_t n; u4c number; } ground_t;
static struct { ground_t t[256]; int n; text_t now; int asked; } ground;
static void ground_forget(void) {
	for (int i = 0; i < ground.n; i++) free(ground.t[i].p);
	ground.n = ground.asked = 0;
}
enum { GROUND_SAME = 0, GROUND_PLAIN, GROUND_WHOLE, GROUND_GAME };
/* What a tile is; ground.now is its description when it is GROUND_PLAIN. */
static long ground_kind(const bval *a, const bval *type, const bval *area) {
	thing_type_t *t = type_of(a);
	if (!t) return halt_about(ASK_TYPE, a);
	if (!(t->kind & THING_LISTED) || t->kind & (THING_NEVER | THING_GAME | THING_ASKS) || field_set(a, word.export_frame) || !field_set(a, word.should_save)) return GROUND_GAME;
	bval x, place;
	u4c n = 0;
	if (!eng.read_var(a, word.contents, &x)) return halt(FAILED);
	bval *items = list_items(&x, 0, &n);
	drop(&x);
	if (!items) return halt(FAILED);
	long is = GROUND_PLAIN;
	for (u4c i = 0; i < n && is == GROUND_PLAIN; i++) {
		if (items[i].type == B_MOB) { is = GROUND_GAME; break; }
		if (!field_set(&items[i], word.should_save)) continue;
		if (!eng.read_var(&items[i], word.loc, &x)) { is = halt(FAILED); break; }
		int here = same_value(&x, a);
		drop(&x);
		if (!here) continue; /* the save covers the whole tile */
		thing_type_t *kind = type_of(&items[i]);
		if (!kind) is = halt_about(ASK_TYPE, &items[i]);
		else if (!(kind->kind & THING_NEVER)) is = GROUND_WHOLE;
	}
	drop_items(items, n);
	if (is != GROUND_PLAIN) return is;
	table_t *table = &tables[t->table - 1];
	for (u4c i = 0; i < t->extra_count; i += 2) if (t->extras[i] && !t->extras[i + 1] && field_set(a, t->extras[i])) return GROUND_GAME;
	text_t *b = &ground.now;
	b->n = 0;
	if (!eng.read_var(a, word.type, &x) || !eng.read_var(a, word.loc, &place)) return halt(FAILED);
	int same = same_value(&x, type) && same_value(&place, area), changed = 0, asking = 0;
	char h[60]; int k = snprintf(h, sizeof h, "%llx %llx ", (unsigned long long)value_key(&x), (unsigned long long)value_key(&place));
	text_put(b, h, (size_t)k);
	drop(&x); drop(&place);
	for (u4c i = 0; i < t->name_count + t->extra_count; i++) {
		u4c name;
		if (i < t->name_count) name = t->names[i];
		else {
			u4c e = i++ - t->name_count;
			if (e + 1 >= t->extra_count || !t->extras[e + 1] || (t->extras[e] && !field_set(a, t->extras[e]))) continue;
			name = t->extras[e + 1];
		}
		field_t *f = find_field(table, name);
		if (!f || f->flags & FIELD_RUNTIME) continue;
		if (f->flags & FIELD_UNKNOWN) { if (!asking++) { walk.flags.n = 0; halt_about(ASK_FLAGS, a); } row_add(&walk.flags, name_value(name)); continue; }
		if (asking) continue;
		if (f->flags & FIELD_ASK) return GROUND_GAME;
		if (!eng.read_var(a, name, &x)) return halt(FAILED);
		if (!(f->flags & FIELD_DEFAULT && is_default(f, &x))) {
			/* A path is not read back from a template (plain_cell_fields). */
			if (!plain_type(x.type) || path_type(x.type)) is = GROUND_WHOLE;
			else { changed = 1; k = snprintf(h, sizeof h, " %lx=", (unsigned long)name); text_put(b, h, (size_t)k); if (!put_plain(b, &x)) is = halt(FAILED); }
		}
		drop(&x);
		if (is != GROUND_PLAIN) return is;
	}
	if (asking) return STOPPED;
	return same && !changed ? GROUND_SAME : GROUND_PLAIN;
}
/* What the game has to say before it asks again, or -1. */
static bval question(void) {
	static const char *const asks[] = { "", "type", "flags", "lists" };
	if (walk.stop < ASK_TYPE || walk.stop > ASK_LISTS) return num_value(-1);
	row_t r; memset(&r, 0, sizeof r);
	row_add(&r, name_value(eng.add_str(asks[walk.stop]))); row_add(&r, walk.asked);
	if (walk.stop == ASK_FLAGS) for (u4c i = 0; i < walk.flags.n; i++) row_add(&r, walk.flags.v[i]);
	bval out = row_list(r.v, r.n);
	free(r.v);
	return out;
}

NATIVE(savestream_ground) {
	session_t *s = n > 7 && engine_ready() ? session_value(&v[0]) : NULL;
	if (!s || walk.b != &waiting[s - sessions]) return num_value(-1);
	int last = (int)v[4].data.num, count = 0, why = 0, x = (int)v[3].data.num;
	float code = -1;
	row_t r; memset(&r, 0, sizeof r);
	row_add(&r, num_value(0)); row_add(&r, num_value(0));
	ground.asked = 0; walk.stop = ON; walk.asked = null_value();
	for (; x <= last; x++) {
		xyz_t at = { (short)x, (short)v[2].data.num, (short)v[1].data.num, 0 };
		bval tile;
		if (!eng.locate(&at, &tile)) { walk.stop = FAILED; break; }
		long is = tile.type == B_TURF ? ground_kind(&tile, &v[5], &v[6]) : GROUND_GAME;
		drop(&tile);
		if (is == STOPPED) break;
		float number = is == GROUND_SAME ? 0 : -1;
		if (is == GROUND_PLAIN && v[7].type != B_NULL)
			for (int i = 0; i < ground.n; i++) if (ground.t[i].n == ground.now.n && !memcmp(ground.t[i].p, ground.now.p, ground.now.n)) {
				number = (float)ground.t[i].number;
				if (i) { ground_t up = ground.t[i]; ground.t[i] = ground.t[i - 1]; ground.t[i - 1] = up; } /* the usual ones first */
				break;
			}
		if (number < 0) { why = is == GROUND_WHOLE ? 1 : 2; ground.asked = is == GROUND_PLAIN && v[7].type != B_NULL; break; }
		if (number != code) { if (count) { row_add(&r, num_value(code)); row_add(&r, num_value((float)count)); } code = number; count = 0; }
		count++;
	}
	bval out;
	if (walk.stop != ON) { out = question(); drop(&walk.asked); walk.asked = null_value(); }
	else {
		if (count) { row_add(&r, num_value(code)); row_add(&r, num_value((float)count)); }
		r.v[0] = num_value((float)x); r.v[1] = num_value((float)why);
		out = row_list(r.v, r.n);
	}
	free(r.v);
	return out;
}
NATIVE(savestream_template) {
	if (n < 1 || !ground.asked || ground.n == 256 || ground.now.failed) return num_value(0);
	ground_t *t = &ground.t[ground.n];
	if (!(t->p = malloc(ground.now.n))) return num_value(0);
	memcpy(t->p, ground.now.p, t->n = ground.now.n);
	t->number = (u4c)v[0].data.num;
	ground.n++; ground.asked = 0;
	return num_value(1);
}

NATIVE(savestream_things) {
	session_t *s = n > 2 && engine_ready() ? session_value(&v[0]) : NULL;
	if (!s) return num_value(0);
	find_words();
	places_clear(&walk.things); places_clear(&walk.lists); ground_forget();
	walk.b = &waiting[s - sessions];
	walk.storage = v[1]; /* the game's one map_storage: it outlives the save */
	walk.levels = v[2].type == B_NUM; walk.level = walk.levels ? v[2].data.num : 0;
	walk.entries = walk.list_count = 0;
	return num_value(1);
}

NATIVE(savestream_type) {
	if (n < 6 || !engine_ready() || !table_value(&v[1])) return num_value(0);
	find_words();
	bval type;
	if (!eng.read_var(&v[0], word.type, &type)) return num_value(0);
	u4c at = places_get(&walk.types, value_key(&type));
	if (!at) {
		if (thing_type_count == thing_type_cap) {
			u4c cap = thing_type_cap ? thing_type_cap * 2 : 256;
			thing_type_t *p = realloc(thing_types, cap * sizeof *p);
			if (!p) return num_value(0);
			thing_types = p; thing_type_cap = cap;
		}
		memset(&thing_types[thing_type_count], 0, sizeof *thing_types);
		at = ++thing_type_count;
		if (!places_put(&walk.types, value_key(&type), at)) { thing_type_count--; return num_value(0); }
	}
	thing_type_t *t = &thing_types[at - 1];
	t->type = value_key(&type); t->table = (u4c)v[1].data.num; t->kind = (u4c)v[2].data.num;
	drop(&type);
	for (int half = 0; half < 2; half++) {
		u4c count = 0;
		bval *items = v[3 + half].type == B_LIST ? list_items(&v[3 + half], 0, &count) : NULL;
		u4c *to = calloc(count + 1, sizeof *to);
		if (!to) { drop_items(items, count); return num_value(0); }
		/* The names are held by the type's table. */
		for (u4c i = 0; i < count; i++) if (items[i].type == B_STR) { to[i] = items[i].data.ref; eng.incref(&items[i]); }
		drop_items(items, count);
		if (half) { free(t->extras); t->extras = to; t->extra_count = count; } else { free(t->names); t->names = to; t->name_count = count; }
	}
	if (v[5].type == B_LIST) {
		u4c count = 0;
		bval *items = list_items(&v[5], 0, &count);
		for (u4c i = 0; i < t->list_count; i++) free(t->lists[i].text);
		t->list_count = 0; t->lists_known = 1;
		for (u4c i = 0; items && i + 1 < count && t->list_count < 8; i += 2) {
			u4c m = 0;
			bval *inner = items[i].type == B_STR && items[i + 1].type == B_LIST ? list_items(&items[i + 1], 1, &m) : NULL;
			text_t b; memset(&b, 0, sizeof b);
			if (inner && put_scalar_items(&b, inner, m) && !b.failed) {
				default_list_t *d = &t->lists[t->list_count++];
				d->name = items[i].data.ref; d->text = b.p; d->n = b.n;
			} else free(b.p);
			drop_items(inner, m);
		}
		drop_items(items, count);
	}
	return num_value(1);
}

/* The rows of walk.left as lists for the game. */
static bval left_lists(void) {
	row_t rows; memset(&rows, 0, sizeof rows);
	for (u4c i = 0; i < walk.left.n;) {
		row_t one; memset(&one, 0, sizeof one);
		row_add(&one, walk.left.v[i]); row_add(&one, walk.left.v[i + 1]);
		float inside = walk.left.v[i + 2].data.num;
		i += 3;
		bval contents = null_value();
		if (inside >= 0) { contents = row_list(&walk.left.v[i], (u4c)inside); i += (u4c)inside; }
		row_add(&one, contents);
		u4c names = (u4c)walk.left.v[i++].data.num;
		for (u4c k = 0; k < names; k++) row_add(&one, walk.left.v[i++]);
		row_add(&rows, row_list(one.v, one.n));
		drop(&contents);
		free(one.v);
	}
	bval out = row_list(rows.v, rows.n);
	row_drop(&rows, 0); free(rows.v);
	return out;
}

NATIVE(savestream_export) {
	session_t *s = n > 7 && engine_ready() ? session_value(&v[0]) : NULL;
	if (!s || walk.b != &waiting[s - sessions] || v[3].type != B_LIST || v[5].type != B_LIST) return num_value(0);
	/* What the game numbered since the last call. */
	u4c entries = (u4c)v[4].data.num, lists = (u4c)v[6].data.num;
	if (entries < walk.entries || lists < walk.list_count) return num_value(0);
	bval x;
	for (; walk.entries < entries; ) {
		bval at = num_value((float)++walk.entries);
		if (!eng.read_index(&v[3], &at, &x)) return num_value(-1);
		if (x.type != B_NULL) places_put(&walk.things, value_key(&x), walk.entries);
		drop(&x);
	}
	for (; walk.list_count < lists; ) {
		bval at = num_value((float)++walk.list_count);
		if (!eng.read_index(&v[5], &at, &x)) return num_value(-1);
		if (x.type == B_LIST) places_put(&walk.lists, value_key(&x), walk.list_count);
		drop(&x);
	}
	walk.pins = v[3]; walk.known_entries = entries; walk.depth = (u4c)v[7].data.num;
	walk.stop = ON; walk.asked = null_value();
	walk.made.n = walk.made_lists.n = walk.owners.n = walk.later.n = walk.left.n = walk.held.n = walk.asks.n = walk.flags.n = 0;
	size_t start = walk.b->n;
	long id = put_thing(&v[1], 1, v[2].type == B_NUM ? (u4c)v[2].data.num : 0);
	bval out;
	if (id > 0 && !walk.b->failed) {
		bval parts[5] = { row_list(walk.made.v, walk.made.n), row_list(walk.made_lists.v, walk.made_lists.n),
			row_list(walk.owners.v, walk.owners.n), row_list(walk.later.v, walk.later.n), left_lists() };
		out = row_list(parts, 5);
		for (int i = 0; i < 5; i++) drop(&parts[i]);
	} else {
		/* Nothing of it happened. */
		walk.b->n = start; walk.b->failed = 0;
		for (u4c i = 0; i < walk.made.n; i++) places_remove(&walk.things, value_key(&walk.made.v[i]));
		for (u4c i = 0; i < walk.made_lists.n; i++) places_remove(&walk.lists, value_key(&walk.made_lists.v[i]));
		walk.entries = entries; walk.list_count = lists;
		out = id == STOPPED && walk.stop != DECLINED ? question() : num_value(0);
	}
	drop(&walk.asked); walk.asked = null_value();
	row_drop(&walk.made, 0); row_drop(&walk.made_lists, 0); row_drop(&walk.later, 0); row_drop(&walk.held, 0); row_drop(&walk.left, 0);
	return out;
}
