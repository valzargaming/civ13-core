// Shared async HTTP client and fail-closed rust_g availability guard.
//
// Routes non-loopback HTTP(S) requests through core_sidecar_http() whenever the
// loopback sidecar is configured and should_route_url(url) is TRUE, failing closed
// (never falling back to raw rust_g) if the sidecar rejects or fails the request.
// Loopback URLs and unconfigured-sidecar requests use send_raw(), which either
// invokes an injected http_transport callback or calls rust_g's async HTTP procs
// via call_ext() with a midnight-wrap-safe world.timeofday deadline and a
// per-service cap on abandoned timed-out handles.

#define CORE_HAS_HTTP_CLIENT 1
#define CORE_HTTP_DEFAULT_TIMEOUT 100
#define CORE_HTTP_ABANDONED_LIMIT 4
#define CORE_RUSTG_JOB_NO_RESULTS_YET "NO RESULTS YET"

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/core_http_client_type = /datum/core_http_client
var/global/datum/core_http_client/core_http_client_instance = null

/// Cached fail-closed check for whether the rust_g native library is available on disk.
/proc/core_rust_g_available()
	var/static/checked = FALSE
	var/static/available = FALSE
	if (!checked)
		checked = TRUE
		available = core_hooks().rust_g_available() ? TRUE : FALSE
	return available

/// Returns the shared /datum/core_http_client singleton, made on first use.
/proc/core_http_client()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/core_http_client
#endif
	if (!core_http_client_instance)
		core_http_client_instance = new core_http_client_type
	return core_http_client_instance

#ifdef CORE_HAS_SIDECAR_HTTP
/proc/core_http_client_sidecar_post(method, url, body, list/headers, timeout_ds = CORE_HTTP_DEFAULT_TIMEOUT)
	var/datum/core_http_client/client = core_http_client()
	if (client.http_transport || core_rust_g_available())
		var/raw_res = client.send_raw(method, url, body, headers, timeout_ds)
		if (isnull(raw_res) && client.last_error && !core_sidecar_http().last_error)
			core_sidecar_http().last_error = client.last_error
		return raw_res
	return core_hooks().http_post(url, body, headers)

var/global/core_http_client_sidecar_bound = core_http_client_bind_sidecar()

/proc/core_http_client_bind_sidecar()
	core_sidecar_http_default_transport = CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(core_http_client_sidecar_post))
	return TRUE
#endif

/datum/core_http_client
	var/abandoned_limit = CORE_HTTP_ABANDONED_LIMIT
	var/default_timeout_ds = CORE_HTTP_DEFAULT_TIMEOUT
	// service key -> list of timed-out rust_g job ids still draining
	var/tmp/list/abandoned_by_service = null
	// service key -> TRUE once a cap warning has been logged for that service
	var/tmp/list/capped_services = null
	var/tmp/missing_logged = FALSE
	// Optional injected transport callback: Invoke(method, url, body, list/headers) -> response body text or null.
	var/tmp/datum/callback/http_transport = null
	var/tmp/last_error = null

/// Extracts the service bucket key from an explicit service override or URL host:port.
/datum/core_http_client/proc/service_key_for(url, service = null)
	if (istext(service) && length(service))
		return service
	if (istext(url) && length(url))
		var/list/parts = splittext(url, "/")
		if (length(parts) > 2 && length(parts[3]))
			return parts[3]
	return "other"

/// Prunes completed rust_g handles from the abandoned list for service.
/datum/core_http_client/proc/prune_abandoned(service, lib)
	var/list/abandoned = abandoned_by_service?[service]
	if (!length(abandoned))
		if (abandoned_by_service)
			abandoned_by_service -= service
			if (!length(abandoned_by_service))
				abandoned_by_service = null
		if (capped_services)
			capped_services -= service
			if (!length(capped_services))
				capped_services = null
		return
	for (var/req_id in abandoned.Copy())
		var/done = TRUE
		if (istext(lib) && length(lib))
			try
				done = (call_ext(lib, "http_check_request")(req_id) != CORE_RUSTG_JOB_NO_RESULTS_YET)
			catch
				done = TRUE
		if (done)
			abandoned -= req_id
	if (!length(abandoned))
		abandoned_by_service -= service
		if (!length(abandoned_by_service))
			abandoned_by_service = null
	var/limit = isnum(abandoned_limit) ? max(0, round(abandoned_limit)) : CORE_HTTP_ABANDONED_LIMIT
	if (length(abandoned) < limit && capped_services)
		capped_services -= service
		if (!length(capped_services))
			capped_services = null

/// Validates method/url, routes eligible outbound requests through core_sidecar_http(),
/// and otherwise delegates to send_raw(). Returns 2xx body text or null. Sleeps.
/datum/core_http_client/proc/request(method, url, body = "", list/headers = null, timeout_ds = CORE_HTTP_DEFAULT_TIMEOUT, service = null)
	last_error = null
	if (!istext(method) || !length(method))
		last_error = "invalid_method"
		return null
	var/req_method = uppertext(method)
	if (!(req_method in list("GET", "POST", "PUT", "DELETE", "PATCH", "HEAD")))
		last_error = "invalid_method"
		return null
	if (!istext(url) || !length(url))
		last_error = "invalid_url"
		return null
	var/lower_url = lowertext(url)
	if (copytext(lower_url, 1, 8) != "http://" && copytext(lower_url, 1, 9) != "https://")
		last_error = "invalid_url"
		return null
	var/req_body = isnull(body) ? "" : (istext(body) ? body : "[body]")
	var/effective_timeout = (isnum(timeout_ds) && timeout_ds > 0) ? timeout_ds : default_timeout_ds
#ifdef CORE_HAS_SIDECAR_HTTP
	var/datum/sidecar_http/sidecar = core_sidecar_http()
	if (sidecar && sidecar.should_route_url(url))
		var/list/sidecar_resp = sidecar.send_request(req_method, url, req_body, headers, effective_timeout * 100)
		if (!islist(sidecar_resp) || !sidecar_resp["ok"])
			last_error = sidecar.last_error ? sidecar.last_error : "sidecar_error"
			return null
		var/sidecar_code = sidecar_resp["status_code"]
		if (!isnum(sidecar_code) || sidecar_code < 200 || sidecar_code >= 300)
			last_error = isnum(sidecar_code) ? "http_status_[sidecar_code]" : "sidecar_error"
			return null
		return istext(sidecar_resp["body"]) ? sidecar_resp["body"] : ""
#endif
	return send_raw(req_method, url, req_body, headers, effective_timeout, service)

/// Sends an HTTP request directly via http_transport or async rust_g without sidecar routing.
/// MUST NEVER call should_route_url() to prevent recursion from sidecar_http.send_http(). Sleeps.
/datum/core_http_client/proc/send_raw(method, url, body = "", list/headers = null, timeout_ds = CORE_HTTP_DEFAULT_TIMEOUT, service = null)
	last_error = null
	if (!istext(method) || !length(method))
		last_error = "invalid_method"
		return null
	var/req_method = uppertext(method)
	if (!(req_method in list("GET", "POST", "PUT", "DELETE", "PATCH", "HEAD")))
		last_error = "invalid_method"
		return null
	if (!istext(url) || !length(url))
		last_error = "invalid_url"
		return null
	var/lower_url = lowertext(url)
	if (copytext(lower_url, 1, 8) != "http://" && copytext(lower_url, 1, 9) != "https://")
		last_error = "invalid_url"
		return null
	var/req_body = isnull(body) ? "" : (istext(body) ? body : "[body]")
	var/effective_timeout = (isnum(timeout_ds) && timeout_ds > 0) ? timeout_ds : default_timeout_ds
	if (http_transport)
		var/transport_res = null
		try
			transport_res = http_transport.Invoke(req_method, url, req_body, headers)
		catch
			last_error = "transport_error"
			return null
		if (!istext(transport_res))
			if (!last_error)
				last_error = "transport_error"
			return null
		return transport_res
	if (!core_rust_g_available())
		last_error = "rust_g_unavailable"
		if (!missing_logged)
			missing_logged = TRUE
			core_hooks().log_core("Core HTTP: rust_g is unavailable; outbound HTTP requests are off.")
		return null
	var/lib = core_hooks().rust_g_library()
	if (!istext(lib) || !length(lib))
		last_error = "rust_g_unavailable"
		return null
	var/svc = service_key_for(url, service)
	prune_abandoned(svc, lib)
	var/limit = isnum(abandoned_limit) ? max(0, round(abandoned_limit)) : CORE_HTTP_ABANDONED_LIMIT
	var/list/abandoned = abandoned_by_service?[svc]
	if (length(abandoned) >= limit)
		if (!capped_services?[svc])
			if (!capped_services)
				capped_services = list()
			capped_services[svc] = TRUE
			core_hooks().log_core("Core HTTP: [length(abandoned)] timed-out requests are still pending for [svc]; dropping new requests until they finish.")
		last_error = "service_capped"
		return null
	var/headers_json = (islist(headers) && length(headers)) ? json_encode(headers) : ""
	var/req_id = null
	var/raw = null
	try
		req_id = call_ext(lib, "http_request_async")(lowertext(req_method), url, req_body, headers_json, null)
		if (!istext(req_id) || !length(req_id) || isnull(text2num(req_id)))
			last_error = "transport_error"
			return null
		var/started = world.timeofday
		var/subtick_polls = 0
		var/max_polls = max(10, round(effective_timeout) * 2 + 16)
		var/timed_out = TRUE
		for (var/poll_iter = 0, poll_iter < max_polls, poll_iter++)
			raw = call_ext(lib, "http_check_request")(req_id)
			if (raw != CORE_RUSTG_JOB_NO_RESULTS_YET)
				timed_out = FALSE
				break
			var/elapsed = world.timeofday - started
			if (elapsed < 0)
				elapsed += 864000
			if (elapsed >= effective_timeout)
				break
			if (++subtick_polls <= 2)
				sleep(0)
			else
				sleep(1)
		if (timed_out)
			if (!abandoned)
				abandoned = list()
				if (!abandoned_by_service)
					abandoned_by_service = list()
				abandoned_by_service[svc] = abandoned
			abandoned += req_id
			last_error = "timeout"
			return null
	catch
		last_error = "transport_error"
		return null
	if (!istext(raw) || !length(raw))
		last_error = "invalid_response"
		return null
	var/list/decoded = null
	try
		decoded = json_decode(raw)
	catch
		last_error = "invalid_response"
		return null
	if (!islist(decoded))
		last_error = "invalid_response"
		return null
	var/code = decoded["status_code"]
	if (!isnum(code) || code < 200 || code >= 300)
		last_error = isnum(code) ? "http_status_[code]" : "invalid_response"
		return null
	return istext(decoded["body"]) ? decoded["body"] : ""
