// Unloaded-object store client backed by a local loopback HTTP storage gateway.
//
// Extends /datum/unloaded_store (declared in core/datums/lazy_ref.dm so
// core_base.dme stays standalone) with opt-in HTTP object storage operations.
// Objects are keyed by validated relative store keys and exchanged as JSON
// payloads over 127.0.0.1:<port> with a shared X-Storage-Token header.
//
// Callers may inject http_transport (a /datum/callback accepting
// (method, url, body, list/headers)) or implement core_hooks().http_request()
// using their HTTP library (for example rust_g) without making the core depend
// on a native library at boot.
//
// Fails closed when disabled, misconfigured, non-loopback, given an invalid
// key, or given an oversized payload. Tokens and payloads are never logged.

#define UNLOADED_STORE_DEFAULT_MAX_BYTES 131072
#define UNLOADED_STORE_HARD_MAX_BYTES 4194304
#define UNLOADED_STORE_MIN_TOKEN_LEN 32
#define UNLOADED_STORE_KEY_MAX_LEN 128

/// TRUE for a safe relative store key (1-128 lowercase alphanumerics or _ . / -), with no "..", leading "/" or "\".
/proc/unloaded_store_key_valid(store_key)
	if (!istext(store_key) || !length(store_key) || length(store_key) > UNLOADED_STORE_KEY_MAX_LEN)
		return FALSE
	if (copytext(store_key, 1, 2) == "/")
		return FALSE
	if (findtext(store_key, "..") || findtext(store_key, "\\"))
		return FALSE
	for (var/i = 1, i <= length(store_key), i++)
		var/c = text2ascii(store_key, i)
		if (!((c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95 || c == 46 || c == 47 || c == 45))
			return FALSE
	return TRUE

/// TRUE strictly for http://127.0.0.1:<port> URLs (canonical port 1-65535), with optional "/" path.
/proc/unloaded_store_loopback_url_valid(url)
	if (!istext(url) || copytext(url, 1, 18) != "http://127.0.0.1:")
		return FALSE
	var/slash = findtext(url, "/", 18)
	var/port_text = slash ? copytext(url, 18, slash) : copytext(url, 18)
	if (!length(port_text) || length(port_text) > 5)
		return FALSE
	for (var/i = 1, i <= length(port_text), i++)
		var/c = text2ascii(port_text, i)
		if (c < 48 || c > 57)
			return FALSE
	var/port_num = text2num(port_text)
	if (!isnum(port_num) || port_num < 1 || port_num > 65535 || "[port_num]" != port_text)
		return FALSE
	return TRUE

/datum/unloaded_store
	var/host = "127.0.0.1"
	var/port = 0
	var/token = null
	var/max_payload_bytes = UNLOADED_STORE_DEFAULT_MAX_BYTES
	// Optional injected transport callback: Invoke(method, url, body, list/headers) -> response text or null.
	var/datum/callback/http_transport = null
	// Short safe error code from the last refused or failed operation; never holds tokens or payloads.
	var/last_error = null

/// Configures the loopback HTTP storage gateway. Returns TRUE when ready to serve requests.
/datum/unloaded_store/proc/configure(new_port, new_token, new_max_payload_bytes = UNLOADED_STORE_DEFAULT_MAX_BYTES)
	port = 0
	token = null
	last_error = null
	if (host != "127.0.0.1")
		last_error = "non_loopback_host"
		core_hooks().log_core("Unloaded store: host must be 127.0.0.1; store stays off.")
		return FALSE
	if (!isnum(new_port) || new_port < 1024 || new_port > 65535 || new_port != round(new_port))
		last_error = "invalid_port"
		core_hooks().log_core("Unloaded store: port must be an integer from 1024 to 65535; store stays off.")
		return FALSE
	var/cleaned_token = trim(new_token)
	if (!istext(cleaned_token) || length(cleaned_token) < UNLOADED_STORE_MIN_TOKEN_LEN)
		last_error = "invalid_token"
		core_hooks().log_core("Unloaded store: token is missing or shorter than [UNLOADED_STORE_MIN_TOKEN_LEN] characters; store stays off.")
		return FALSE
	if (!isnum(new_max_payload_bytes) || new_max_payload_bytes < 1 || new_max_payload_bytes > UNLOADED_STORE_HARD_MAX_BYTES || new_max_payload_bytes != round(new_max_payload_bytes))
		last_error = "invalid_max_payload_bytes"
		core_hooks().log_core("Unloaded store: max_payload_bytes must be an integer from 1 to [UNLOADED_STORE_HARD_MAX_BYTES]; store stays off.")
		return FALSE
	port = new_port
	token = cleaned_token
	max_payload_bytes = new_max_payload_bytes
	return TRUE

/// TRUE when configured for loopback HTTP with a valid port, token length and payload cap.
/datum/unloaded_store/proc/is_ready()
	if (host != "127.0.0.1")
		return FALSE
	if (!isnum(port) || port < 1024 || port > 65535 || port != round(port))
		return FALSE
	if (!istext(token) || length(token) < UNLOADED_STORE_MIN_TOKEN_LEN)
		return FALSE
	if (!isnum(max_payload_bytes) || max_payload_bytes < 1 || max_payload_bytes > UNLOADED_STORE_HARD_MAX_BYTES || max_payload_bytes != round(max_payload_bytes))
		return FALSE
	return TRUE

/// The validated loopback URL for store_key, or null when unready or the key is rejected.
/datum/unloaded_store/proc/object_url(store_key)
	if (!is_ready())
		last_error = "not_ready"
		return null
	if (!unloaded_store_key_valid(store_key))
		last_error = "invalid_key"
		return null
	var/url = "http://[host]:[port]/objects/[url_encode(store_key)]"
	if (!unloaded_store_loopback_url_valid(url))
		last_error = "non_loopback_url"
		return null
	return url

/// Sends one loopback HTTP request via http_transport or core_hooks().http_request(). Sleeps.
/datum/unloaded_store/proc/send_http(method, url, body, list/headers)
	if (!unloaded_store_loopback_url_valid(url))
		last_error = "non_loopback_url"
		return null
	var/answer = null
	try
		if (http_transport)
			answer = http_transport.Invoke(method, url, body, headers)
		else
			answer = core_hooks().http_request(method, url, body, headers)
	catch
		last_error = "transport_error"
		return null
	if (!istext(answer))
		last_error = "transport_error"
		return null
	return answer

/// Stores payload_json under store_key. Returns TRUE only on an explicit ok response. Sleeps.
/datum/unloaded_store/proc/put_object(store_key, payload_json)
	last_error = null
	var/url = object_url(store_key)
	if (!url)
		return FALSE
	if (!istext(payload_json) || !length(payload_json))
		last_error = "invalid_payload"
		return FALSE
	if (length(payload_json) > max_payload_bytes)
		last_error = "payload_too_large"
		return FALSE
	var/decoded_check = null
	try
		decoded_check = json_decode(payload_json)
	catch
		last_error = "invalid_json"
		return FALSE
	// Keep unused local silent in static checks while verifying JSON parsed cleanly.
	if (isnull(decoded_check) && trim(payload_json) != "null")
		last_error = "invalid_json"
		return FALSE
	var/list/headers = list("Content-Type" = "application/json", "X-Storage-Token" = token)
	var/response = send_http("PUT", url, payload_json, headers)
	if (!istext(response) || !length(response))
		if (!last_error)
			last_error = "transport_error"
		return FALSE
	var/list/reply = null
	try
		reply = json_decode(response)
	catch
		last_error = "bad_response"
		return FALSE
	if (!islist(reply) || !("ok" in reply) || isnull(reply["ok"]) || !reply["ok"])
		last_error = islist(reply) && ("ok" in reply) && !isnull(reply["ok"]) ? "request_refused" : "bad_response"
		return FALSE
	return TRUE

/// Fetches the JSON payload stored under store_key, or null on miss or failure. Sleeps.
/// Accepts either a gateway envelope ({"ok": true, "payload_json": "..."}) or a raw JSON body.
/datum/unloaded_store/proc/get_object(store_key)
	last_error = null
	var/url = object_url(store_key)
	if (!url)
		return null
	var/list/headers = list("X-Storage-Token" = token)
	var/response = send_http("GET", url, "", headers)
	if (!istext(response) || !length(response))
		if (!last_error)
			last_error = "transport_error"
		return null
	// Allow headroom for JSON string escaping and envelope fields before enforcing max_payload_bytes.
	var/transport_cap = max(max_payload_bytes * 2 + 512, 65536)
	if (length(response) > transport_cap)
		last_error = "payload_too_large"
		return null
	var/decoded = null
	try
		decoded = json_decode(response)
	catch
		last_error = "bad_response"
		return null
	var/has_ok = islist(decoded) && ("ok" in decoded) && !isnull(decoded["ok"])
	var/is_ok_envelope = has_ok && decoded["ok"] && ("payload_json" in decoded)
	var/is_error_envelope = has_ok && !decoded["ok"] && (("error" in decoded) && !isnull(decoded["error"]) || ("detail" in decoded) && !isnull(decoded["detail"]) || ("payload_json" in decoded))
	if (is_error_envelope)
		last_error = "request_refused"
		return null
	if (is_ok_envelope)
		var/payload = decoded["payload_json"]
		if (!istext(payload))
			last_error = "bad_response"
			return null
		if (length(payload) > max_payload_bytes)
			last_error = "payload_too_large"
			return null
		return payload
	if (length(response) > max_payload_bytes)
		last_error = "payload_too_large"
		return null
	return response

/// Deletes store_key from the storage gateway. Returns TRUE only on an explicit ok response. Sleeps.
/datum/unloaded_store/proc/delete_object(store_key)
	last_error = null
	var/url = object_url(store_key)
	if (!url)
		return FALSE
	var/list/headers = list("X-Storage-Token" = token)
	var/response = send_http("DELETE", url, "", headers)
	if (!istext(response) || !length(response))
		if (!last_error)
			last_error = "transport_error"
		return FALSE
	var/list/reply = null
	try
		reply = json_decode(response)
	catch
		last_error = "bad_response"
		return FALSE
	if (!islist(reply) || !("ok" in reply) || isnull(reply["ok"]) || !reply["ok"])
		last_error = islist(reply) && ("ok" in reply) && !isnull(reply["ok"]) ? "request_refused" : "bad_response"
		return FALSE
	return TRUE

#undef UNLOADED_STORE_DEFAULT_MAX_BYTES
#undef UNLOADED_STORE_HARD_MAX_BYTES
#undef UNLOADED_STORE_MIN_TOKEN_LEN
#undef UNLOADED_STORE_KEY_MAX_LEN
