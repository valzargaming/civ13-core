// Game-neutral loopback proc-http sidecar client for routing outbound HTTP requests out of DreamDaemon.
//
// Posts JSON envelopes to http://127.0.0.1:<port>/request with X-Service-Token.
// Never routes loopback (127.0.0.1) URLs through itself to prevent recursion with
// local sidecars. Fails closed when unconfigured, invalid, or oversized.
//
// Games may inject http_transport (a /datum/callback accepting
// (method, url, body, list/headers)) or override send_http() / core_hooks().http_post()
// without making civ13-core depend on a native HTTP library.

#define CORE_HAS_SIDECAR_HTTP 1
#define CORE_SIDECAR_HTTP_DEFAULT_MAX_BYTES 131072
#define CORE_SIDECAR_HTTP_HARD_MAX_BYTES 4194304
#define CORE_SIDECAR_HTTP_MIN_TOKEN_LEN 32

var/global/datum/sidecar_http/core_sidecar_http_instance = null
var/global/datum/callback/core_sidecar_http_default_transport = null

/// Returns the shared /datum/sidecar_http singleton, made on first use.
/proc/core_sidecar_http()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/sidecar_http
#endif
	if (!core_sidecar_http_instance)
		core_sidecar_http_instance = new /datum/sidecar_http
	return core_sidecar_http_instance

/// TRUE strictly for http://127.0.0.1:<port> URLs (canonical port 1-65535), with optional "/" path.
/proc/core_loopback_url_valid(url)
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

/datum/sidecar_http
	var/host = "127.0.0.1"
	var/port = 0
	var/token = null
	var/max_payload_bytes = CORE_SIDECAR_HTTP_DEFAULT_MAX_BYTES
	// Optional injected transport callback: Invoke(method, url, body, list/headers) -> response JSON text or null.
	var/datum/callback/http_transport = null
	var/last_error = null

/datum/sidecar_http/proc/configure(new_port, new_token, new_max_payload_bytes = CORE_SIDECAR_HTTP_DEFAULT_MAX_BYTES)
	port = 0
	token = null
	last_error = null
	if (host != "127.0.0.1")
		last_error = "non_loopback_host"
		return FALSE
	if (!isnum(new_port) || new_port < 1024 || new_port > 65535 || new_port != round(new_port))
		last_error = "invalid_port"
		return FALSE
	var/cleaned_token = trim(new_token)
	if (!istext(cleaned_token) || length(cleaned_token) < CORE_SIDECAR_HTTP_MIN_TOKEN_LEN)
		last_error = "invalid_token"
		return FALSE
	if (!isnum(new_max_payload_bytes) || new_max_payload_bytes < 1 || new_max_payload_bytes > CORE_SIDECAR_HTTP_HARD_MAX_BYTES || new_max_payload_bytes != round(new_max_payload_bytes))
		last_error = "invalid_max_payload_bytes"
		return FALSE
	port = new_port
	token = cleaned_token
	max_payload_bytes = new_max_payload_bytes
	return TRUE

/datum/sidecar_http/proc/disable()
	port = 0
	token = null
	http_transport = null
	last_error = null

/datum/sidecar_http/proc/is_ready()
	if (host != "127.0.0.1")
		return FALSE
	if (!isnum(port) || port < 1024 || port > 65535 || port != round(port))
		return FALSE
	if (!istext(token) || length(token) < CORE_SIDECAR_HTTP_MIN_TOKEN_LEN)
		return FALSE
	if (!isnum(max_payload_bytes) || max_payload_bytes < 1 || max_payload_bytes > CORE_SIDECAR_HTTP_HARD_MAX_BYTES || max_payload_bytes != round(max_payload_bytes))
		return FALSE
	return TRUE

/datum/sidecar_http/proc/request_url()
	if (!is_ready())
		return null
	return "http://[host]:[port]/request"

/datum/sidecar_http/proc/should_route_url(url)
	if (!is_ready() || !istext(url) || !length(url))
		return FALSE
	var/lower_url = lowertext(url)
	if (copytext(lower_url, 1, 8) != "http://" && copytext(lower_url, 1, 9) != "https://")
		return FALSE
	// Avoid recursing into local loopback sidecars (proc-db / proc-http).
	if (core_loopback_url_valid(lower_url))
		return FALSE
	return TRUE

/// Sends the JSON envelope to the loopback sidecar endpoint. Games may override to use their own HTTP client.
/datum/sidecar_http/proc/send_http(target_url, encoded_body, list/envelope_headers, timeout_ds = 100)
	if (http_transport)
		try
			return http_transport.Invoke("POST", target_url, encoded_body, envelope_headers)
		catch
			last_error = "transport_error"
			return null
	var/effective_timeout_ds = (isnum(timeout_ds) && timeout_ds > 0) ? timeout_ds : 100
	try
#ifdef CORE_HAS_HTTP_CLIENT
		var/datum/core_http_client/client = core_http_client()
		if (client.http_transport || core_rust_g_available())
			var/raw_res = client.send_raw("POST", target_url, encoded_body, envelope_headers, effective_timeout_ds)
			if (isnull(raw_res) && client.last_error && !last_error)
				last_error = client.last_error
			return raw_res
#else
		if (core_sidecar_http_default_transport)
			return core_sidecar_http_default_transport.Invoke("POST", target_url, encoded_body, envelope_headers, effective_timeout_ds)
#endif
		return core_hooks().http_post(target_url, encoded_body, envelope_headers)
	catch
		last_error = "transport_error"
		return null

/datum/sidecar_http/proc/send_request(method, url, body = "", list/headers = null, timeout_ms = 10000)
	last_error = null
	if (!is_ready())
		last_error = "not_ready"
		return null
	var/req_method = uppertext("[method]")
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
	var/effective_timeout_ms = (isnum(timeout_ms) && timeout_ms > 0) ? min(round(timeout_ms), 60000) : 10000
	var/list/spec = list(
		"method" = req_method,
		"url" = url,
		"body" = istext(body) ? body : "[body]",
		"timeout_ms" = effective_timeout_ms,
	)
	if (islist(headers) && length(headers))
		spec["headers"] = headers
	var/encoded = json_encode(spec)
	if (length(encoded) > max_payload_bytes)
		last_error = "payload_too_large"
		return null
	var/target_url = request_url()
	var/list/envelope_headers = list(
		"Content-Type" = "application/json",
		"X-Service-Token" = token,
	)
	var/timeout_ds = max(1, round((effective_timeout_ms + 99) / 100))
	var/raw = send_http(target_url, encoded, envelope_headers, timeout_ds)
	if (!istext(raw) || !length(raw))
		if (!last_error)
			last_error = "invalid_response"
		return null
	var/list/decoded
	try
		decoded = json_decode(raw)
	catch
		last_error = "invalid_response"
		return null
	if (!islist(decoded) || !decoded["ok"])
		last_error = "request_refused"
		return null
	return list(
		"ok" = TRUE,
		"status_code" = isnum(decoded["status"]) ? decoded["status"] : 200,
		"body" = istext(decoded["body"]) ? decoded["body"] : "",
		"stubbed" = decoded["stubbed"] ? TRUE : FALSE,
	)
