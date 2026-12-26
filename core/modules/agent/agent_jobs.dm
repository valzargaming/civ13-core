// Agent jobs: proc calls that run without holding up the Topic reply.
//
// call_proc (scope call_proc) calls a global proc or a proc on a resolved target with decoded
// arguments. A call that finishes at once answers with its result; one that sleeps answers with a
// job id, and the job action (scope observe) reports it until it is done, and forgets it once it
// has reported the end. At most max_jobs unfinished jobs run at a time; finished ones nobody asked
// about are dropped oldest first to make room.
//
// Game hooks on /datum/agent_api: job_user(A) gives the mob a call runs as (usr), and
// job_output(A, J) collects what that mob was told while the call ran.
// Ported from Civ13's agent control jobs.

#define CORE_HAS_AGENT_JOBS 1

/datum/agent_job
	var/id = null
	var/agent = null
	var/label = null
	var/done = FALSE
	var/result = null
	var/error = null
	var/list/output = null
	var/started = 0

/// This job's state, and its result, error and output once done.
/datum/agent_job/proc/report(datum/agent_api/api)
	var/list/out = list("job" = id, "label" = label, "done" = done ? TRUE : FALSE)
	if (done)
		out["result"] = api.encode(result)
		if (error)
			out["error"] = error
	if (length(output))
		out["output"] = output.Copy()
	return out

/datum/agent_api/var/max_jobs = 16
/datum/agent_api/var/tmp/list/jobs = null
/datum/agent_api/var/tmp/next_job = 1

/// The mob a job for agent A runs as (usr), or null.
/datum/agent_api/proc/job_user(datum/agent_identity/A)
	return null

/// Adds what the job's mob was told while it ran to J.output.
/datum/agent_api/proc/job_output(datum/agent_identity/A, datum/agent_job/J)
	return

/// Starts a job calling procref on target ("global" for a global proc) and returns its report.
/datum/agent_api/proc/run_job(datum/agent_identity/A, label, target, procref, list/arguments)
	LAZYINITLIST(jobs)
	if (jobs.len >= max_jobs)
		for (var/id in jobs)
			var/datum/agent_job/old = jobs[id]
			if (old.done)
				jobs -= id
				break
	if (jobs.len >= max_jobs)
		agent_fail("busy", "Too many unfinished jobs.")
	var/datum/agent_job/J = new
	J.id = "[next_job++]"
	J.agent = A.name
	J.label = label
	J.started = world.time
	jobs[J.id] = J
	execute_job(J, A, target, procref, arguments)
	if (J.done)
		jobs -= J.id
	return J.report(src)

/datum/agent_api/proc/execute_job(datum/agent_job/J, datum/agent_identity/A, target, procref, list/arguments)
	set waitfor = FALSE
	usr = job_user(A)
	try
		if (target == "global")
			J.result = call(procref)(arglist(arguments))
		else
			J.result = call(target, procref)(arglist(arguments))
	catch (var/exception/E)
		J.error = istype(E) ? "[E.name] ([E.file]:[E.line])" : "[E]"
	job_output(A, J)
	J.done = TRUE

/datum/agent_action/call_proc
	name = "call_proc"
	scope = "call_proc"
	reads_only = FALSE

/// args: proc (a name, or a /proc/ path for a global), target (optional; global when left out),
/// arguments (a list of values in the decode() forms).
/datum/agent_action/call_proc/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/procname = req["proc"]
	if (!istext(procname) || !length(procname))
		agent_fail("bad_args", "proc is required")
	var/target = isnull(req["target"]) ? "global" : api.resolve(req["target"])
	var/list/arguments = list()
	if (!isnull(req["arguments"]))
		if (!islist(req["arguments"]))
			agent_fail("bad_args", "arguments must be a list")
		var/list/raw = req["arguments"]
		if (raw.len > 32)
			agent_fail("bad_args", "at most 32 arguments")
		for (var/value in raw)
			arguments += list(api.decode(value))
	var/procref
	if (target == "global")
		procref = text2path(copytext(procname, 1, 2) == "/" ? procname : "/proc/[procname]")
		if (!procref)
			agent_fail("missing_proc", "no global proc [procname]")
	else
		if (api.protected_target(target))
			agent_fail("forbidden", "the agent API's own state is not reachable")
		if (!hascall(target, procname))
			agent_fail("missing_proc", "[target] has no proc [procname]")
		procref = procname
	api.audit(A, "call_proc", "[target == "global" ? "" : "[target] ([agent_ref(target)])."][procname]([agent_plain_text(jointext(arguments, ", "))])")
	return api.run_job(A, "call_proc [procname]", target, procref, arguments)

/datum/agent_action/job
	name = "job"

/// args: job (the id call_proc answered with).
/datum/agent_action/job/perform(datum/agent_api/api, datum/agent_identity/A, list/req)
	var/datum/agent_job/J = api.jobs ? api.jobs["[req["job"]]"] : null
	if (!J || J.agent != A.name)
		agent_fail("not_found", "no such job")
	// A finished job is answered once: keeping it would keep what it returned alive.
	if (J.done)
		api.jobs -= J.id
	return J.report(api)
