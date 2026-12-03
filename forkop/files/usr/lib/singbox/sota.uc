// SOTA Connect access key as a subscription source: sota://<access key>[?api=<API base URL>].
//
// The SOTA API is not a subscription panel: it lists the locations of an account and hands out a
// sing-box configuration per location. Forkop asks for every location, keeps their servers in a
// sing-box subscription file of its own and gives the core that file as a local provider, which
// the core reads again on its own each time the file changes. The dashboard then shows the
// locations as the servers of an ordinary subscription.
//
// Mirrors the SOTA router client (sota_api.sh of sota-connect-router): the same endpoints under
// /api/v1/public, the same headers and the same X-HWID, so the router stays the same device.

let fs = require("fs");
let common = require("core.common");
let exec = require("core.exec");
let constants = require("core.constants");
let library = require("core.library");
let core_url = require("core.url");
let uci = require("core.uci");
let worker_process = require("service.worker");
let connections = require("config.connections");
let features = require("singbox.features");

let as_string = common.as_string;
let array_or_empty = common.array_or_empty;
let object_or_empty = common.object_or_empty;

const SCHEME = "sota://";
const DEFAULT_API_URL = "https://sota.ac";
const USER_AGENT = "SotaRouter (OpenWrt)";
const APP_VERSION = "v0.7.20";
// Kept in /etc, which survives a reboot and a sysupgrade: with the API blocked the section keeps
// running on the servers it last got.
const CACHE_DIR = "/etc/forkop/sota";
const STATE_DIR = "/var/run/forkop/sota";
const REQUEST_TIMEOUT = 15;
const REFRESH_SECONDS = 3600;
const RETRY_SECONDS = 300;
// A location's credentials are fetched again this long before they expire.
const EXPIRY_MARGIN_SECONDS = 600;
const WORKER_CHECK_SECONDS = 60;
// SOTA's own helper (package sota-actualizer, Cat Connect Oy) knows where the API moved when its
// address is blocked; its answer is {"api_url":"https://<host>",...} on stdout. It runs after a
// request found no API at all, at most once per ACTUALIZE_MIN_SECONDS, and every
// ACTUALIZE_PERIOD_SECONDS from the worker, as the SOTA router client runs it. A key with its own
// ?api= is pinned to it and never moved.
const ACTUALIZER_BIN = "/usr/bin/sota-actualizer";
const ACTUALIZER_CACHE = "/etc/forkop/sota-actualizer.cache";
const AUTO_API_URL_FILE = "/etc/forkop/sota-api-url";
const ACTUALIZE_STAMP = STATE_DIR + "/actualize.last";
const ACTUALIZE_PERIOD_STAMP = STATE_DIR + "/actualize.periodic";
const ACTUALIZE_MIN_SECONDS = 300;
const ACTUALIZE_PERIOD_SECONDS = 6 * 3600;
// What a location's configuration carries besides its server.
const SKIPPED_TYPES = { direct: true, block: true, dns: true, selector: true, urltest: true, fallback: true };
const GROUP_TYPES = { selector: true, urltest: true, fallback: true };
const REALITY_CLIENT_VERSION = "1.8.1";

function is_source(value) {
    return lc(substr(trim(as_string(value)), 0, length(SCHEME))) == SCHEME;
}

// The length is checked apart: musl, which OpenWrt runs on, refuses a bound above 255 in a
// regular expression ("Invalid contents of {}").
function valid_key(key) {
    key = as_string(key);
    return length(key) >= 8 && length(key) <= 256 && match(key, /^[A-Za-z0-9._~+=-]+$/) != null;
}

function valid_api_url(value) {
    value = as_string(value);
    let scheme = core_url.scheme(value);
    return (scheme == "http" || scheme == "https") && core_url.host(value) != "" &&
        match(value, /[ \t\r\n"'\\]/) == null;
}

// { key, api_url, pinned }, or null for a value that is no SOTA source. api_url is the key's own
// ?api=, which pins it, or the default the actualizer may move.
function parse_source(value) {
    value = trim(as_string(value));
    if (!is_source(value))
        return null;

    let rest = substr(value, length(SCHEME));
    let hash = index(rest, "#");
    if (hash >= 0)
        rest = substr(rest, 0, hash);
    let query = "";
    let marker = index(rest, "?");
    if (marker >= 0) {
        query = substr(rest, marker + 1);
        rest = substr(rest, 0, marker);
    }
    let key = trim(core_url.percent_decode(rtrim(rest, "/")));
    if (!valid_key(key))
        return null;

    let api_url = DEFAULT_API_URL;
    let pinned = false;
    for (let pair in split(query, "&")) {
        let separator = index(pair, "=");
        if (separator < 0 || substr(pair, 0, separator) != "api")
            continue;
        api_url = rtrim(trim(core_url.percent_decode(substr(pair, separator + 1))), "/");
        if (!valid_api_url(api_url))
            return null;
        pinned = true;
    }
    return { key, api_url, pinned };
}

function valid_source(value) {
    return parse_source(value) != null;
}

function safe_name(value) {
    return replace(as_string(value), /[^A-Za-z0-9_.-]/g, "_");
}

// One file per subscription item, so two items of one key never share a provider file.
function cache_path(subscription) {
    return CACHE_DIR + "/" + safe_name(object_or_empty(subscription)[".name"]) + ".json";
}

function state_path(subscription) {
    return STATE_DIR + "/" + safe_name(object_or_empty(subscription)[".name"]) + ".state";
}

// Every SOTA subscription of an enabled section.
function subscriptions() {
    let result = [];
    for (let section in uci.section_objects(constants.FORKOP_CONFIG_NAME, "section")) {
        if (!common.bool_option(section, "enabled", true))
            continue;
        for (let subscription in connections.subscription_items(section))
            if (is_source(connections.subscription_source(subscription)))
                push(result, subscription);
    }
    return result;
}

// What the SOTA router client sends: sha256 of the LAN bridge's MAC, its first 32 hex digits.
function hwid() {
    let mac = trim(fs.readfile("/sys/class/net/br-lan/address") ?? "");
    if (mac == "")
        mac = trim(fs.readfile("/sys/class/net/eth0/address") ?? "");
    if (mac == "")
        mac = "00:00:00:00:00:00";
    let output = exec.output([ "sh", "-c", "printf %s \"$1\" | sha256sum", "sh", mac ]) ?? "";
    return substr(split(trim(output), /[ \t]+/)[0] ?? "", 0, 32);
}

// Without a key for the sign-in requests, which come before the router has one.
function request_headers(key) {
    let headers = [
        "X-App-Version: " + APP_VERSION,
        "Accept-Language: en"
    ];
    if (key != null)
        push(headers, "X-Access-Key: " + key);
    let device = hwid();
    if (device != "")
        push(headers, "X-HWID: " + device);
    return headers;
}

function executable(path) {
    return ((fs.stat(path)?.mode ?? 0) & 0111) != 0;
}

function url_encode(value) {
    value = as_string(value);
    let result = "";
    for (let i = 0; i < length(value); i++) {
        let ch = substr(value, i, 1);
        result += match(ch, /^[A-Za-z0-9_.~-]$/) ? ch : sprintf("%%%02X", ord(ch));
    }
    return result;
}

// { ok, body, error }. curl, when installed, reports the HTTP status; uclient-fetch, which every
// OpenWrt has, fails on any status but 2xx. A body makes it a POST of JSON.
function http_get(url, headers, body) {
    if (body != null)
        headers = [ ...headers, "Content-Type: application/json" ];
    if (executable("/usr/bin/curl")) {
        let argv = [ "curl", "-s", "-m", "" + REQUEST_TIMEOUT, "-A", USER_AGENT, "-w", "\n%{http_code}" ];
        for (let header in headers)
            push(argv, "-H", header);
        if (body != null)
            push(argv, "--data-raw", body);
        push(argv, url);
        let result = exec.capture(argv);
        // No answer at all: the address may be blocked.
        if (result.status != 0)
            return { ok: false, transport: true, error: "the request failed (curl exit code " + result.status + ")" };
        let text = result.stdout;
        let newline = rindex(text, "\n");
        let status = trim(newline >= 0 ? substr(text, newline + 1) : text);
        let body = newline >= 0 ? substr(text, 0, newline) : "";
        if (substr(status, 0, 1) != "2")
            return { ok: false, error: "the API answered HTTP " + status, body };
        return { ok: true, body };
    }

    let argv = [ "uclient-fetch", "-q", "-O", "-", "--timeout=" + REQUEST_TIMEOUT, "--user-agent=" + USER_AGENT ];
    for (let header in headers)
        push(argv, "--header=" + header);
    if (body != null)
        push(argv, "--post-data=" + body);
    push(argv, url);
    let result = exec.capture(argv);
    // An older uclient-fetch has no --header and stops at its usage; curl has always had -H.
    if (result.status != 0)
        return { ok: false, transport: result.status != 8, error: "the request failed (uclient-fetch exit code " + result.status +
            (result.status == 8 ? ": the API answered with an error" : "") +
            (result.status == 1 ? "; if this uclient-fetch cannot send headers, install curl" : "") + ")" };
    return { ok: true, body: result.stdout };
}

// The older endpoints wrap the answer as { code, response }, the newer ones answer flat.
function api_get(api_url, path, headers, body) {
    let answer = http_get(api_url + path, headers, body);
    if (!answer.ok)
        return answer;
    let data = common.parse_json(answer.body);
    if (data == null)
        return { ok: false, error: "the API answered with something that is not JSON" };
    if (type(data) == "object" && data.code != null) {
        if (as_string(data.code) != "OK")
            return { ok: false, error: "the API answered " + as_string(data.code) +
                (data.message != null ? ": " + as_string(data.message) : "") };
        data = data.response;
    }
    return { ok: true, data };
}

// A bare https://<host>, the only answer of the actualizer taken.
function valid_actualized_url(value) {
    return match(as_string(value), /^https:\/\/[A-Za-z0-9][A-Za-z0-9.-]*$/) != null;
}

// The address the actualizer last found, or the default.
function auto_api_url() {
    let url = trim(fs.readfile(AUTO_API_URL_FILE) ?? "");
    return valid_actualized_url(url) ? url : DEFAULT_API_URL;
}

function actualizer_installed() {
    return executable(ACTUALIZER_BIN);
}

function stamp_age(path, now) {
    let last = int(trim(fs.readfile(path) ?? "0"));
    return now - (last > 0 ? last : 0);
}

// Asks the actualizer where the API is now and remembers its answer. Returns the address when it
// moved, or null.
function actualize(current) {
    if (!actualizer_installed())
        return null;
    fs.mkdir(STATE_DIR);
    let result = exec.capture([ ACTUALIZER_BIN, "refresh", "--current-api-url", current, "--cache", ACTUALIZER_CACHE ]);
    if (result.status != 0) {
        exec.log("warn", "sota-actualizer failed (exit code " + result.status + "); the SOTA API stays at " + current);
        return null;
    }
    let found = rtrim(trim(as_string(object_or_empty(common.parse_json(result.stdout)).api_url)), "/");
    if (!valid_actualized_url(found)) {
        exec.log("warn", "sota-actualizer gave no usable API address; the SOTA API stays at " + current);
        return null;
    }
    if (found == current)
        return null;
    if (!common.write_file_atomic(AUTO_API_URL_FILE, found + "\n"))
        exec.log("warn", "Failed to remember the SOTA API address in " + AUTO_API_URL_FILE);
    exec.log("info", "The SOTA API moved from " + current + " to " + found);
    return found;
}

// After a request found no API: at most once per ACTUALIZE_MIN_SECONDS.
function actualize_on_failure(current) {
    let now = common.now_seconds();
    if (!actualizer_installed() || stamp_age(ACTUALIZE_STAMP, now) < ACTUALIZE_MIN_SECONDS)
        return null;
    fs.mkdir(STATE_DIR);
    common.write_file_atomic(ACTUALIZE_STAMP, now + "\n");
    return actualize(current);
}

// From the worker: every ACTUALIZE_PERIOD_SECONDS while some key follows the actualizer.
function actualize_periodically(items) {
    let now = common.now_seconds();
    if (!actualizer_installed() || stamp_age(ACTUALIZE_PERIOD_STAMP, now) < ACTUALIZE_PERIOD_SECONDS)
        return;
    let follows = false;
    for (let subscription in items)
        if (parse_source(connections.subscription_source(subscription))?.pinned === false)
            follows = true;
    if (!follows)
        return;
    fs.mkdir(STATE_DIR);
    common.write_file_atomic(ACTUALIZE_PERIOD_STAMP, now + "\n");
    actualize(auto_api_url());
}

function gate_list(data) {
    if (type(data) == "array")
        return data;
    for (let key in [ "items", "countries", "gates", "list", "data" ])
        if (type(object_or_empty(data)[key]) == "array")
            return data[key];
    return [];
}

function gate_label(gate) {
    let name = trim(as_string(gate.name ?? gate.title ?? gate.country ?? ""));
    if (name == "")
        name = "#" + as_string(gate.id);
    let emoji = trim(as_string(gate.emoji ?? gate.flag ?? ""));
    return emoji != "" && index(name, emoji) < 0 ? emoji + " " + name : name;
}

function clone(value) {
    return common.parse_json(sprintf("%J", value));
}

function usable(outbound) {
    return type(outbound) == "object" && !SKIPPED_TYPES[lc(as_string(outbound.type))];
}

// The server under its location's name, and the servers it dials through after it. Forkop's
// configuration resolves the server's domain itself, so the location's own DNS setup is dropped.
function server_chain(outbound, name, by_tag, depth) {
    let copy = clone(outbound);
    copy.tag = name;
    delete copy.domain_resolver;
    let result = [];
    let detour = as_string(copy.detour);
    delete copy.detour;
    let next = by_tag[detour];
    if (detour != "" && depth < 3 && usable(next)) {
        let next_name = name + " · " + detour;
        copy.detour = next_name;
        result = server_chain(next, next_name, by_tag, depth + 1);
    }
    return [ copy, ...result ];
}

// A location answers a sing-box configuration whose "proxy" outbound is its server, or a group
// of them.
function is_reality(outbound) {
    let tls = object_or_empty(object_or_empty(outbound).tls);
    return object_or_empty(tls.reality).enabled == true;
}

// SOTA's REALITY servers let in only a client that gives version 1.8.1 in its session id, as the
// sing-box SOTA ships does; any other version gets the camouflage site and "reality verification
// failed". The core sends its own version unless tls.reality.client_version names one.
function set_reality_client_version(outbounds, supported) {
    if (!supported)
        return outbounds;
    for (let outbound in outbounds)
        if (is_reality(outbound))
            outbound.tls.reality.client_version = REALITY_CLIENT_VERSION;
    return outbounds;
}

// SOTA gives its REALITY servers the uTLS fingerprint "qq", which sends no X25519MLKEM768 key
// share: newer REALITY servers refuse such a Client Hello, and the core warns about every server
// on each load. A fingerprint that sends one replaces it.
const MLKEM_FINGERPRINTS = { chrome: true, firefox: true, safari: true, random: true, randomized: true };

function set_reality_fingerprint(outbounds) {
    for (let outbound in outbounds) {
        let utls = outbound?.tls?.utls;
        if (is_reality(outbound) && type(utls) == "object" && utls.enabled &&
            !MLKEM_FINGERPRINTS[lc(as_string(utls.fingerprint))])
            utls.fingerprint = "firefox";
    }
    return outbounds;
}

function gate_outbounds(configuration, label) {
    let by_tag = {};
    for (let outbound in array_or_empty(object_or_empty(configuration).outbounds))
        if (type(outbound) == "object" && type(outbound.tag) == "string")
            by_tag[outbound.tag] = outbound;

    let proxy = by_tag.proxy;
    if (type(proxy) != "object")
        return [];
    let members = GROUP_TYPES[lc(as_string(proxy.type))]
        ? filter(map(array_or_empty(proxy.outbounds), (tag) => by_tag[tag]), usable)
        : filter([ proxy ], usable);

    // A member keeps its number from the answer, but REALITY servers go last: a core without
    // tls.reality.client_version fails them (see REALITY_CLIENT_VERSION), and the first server of
    // a provider is the default choice.
    let result = [];
    for (let pass = 0; pass < 2; pass++)
        for (let i = 0; i < length(members); i++) {
            if (is_reality(members[i]) != (pass == 1))
                continue;
            for (let outbound in server_chain(members[i], length(members) == 1 ? label : label + " " + (i + 1), by_tag, 0))
                push(result, outbound);
        }
    return result;
}

function days_from_civil(y, m, d) {
    if (m <= 2)
        y--;
    let era = int((y >= 0 ? y : y - 399) / 400);
    let yoe = y - era * 400;
    let doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1;
    let doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy;
    return era * 146097 + doe - 719468;
}

// Unix time of an ISO 8601 date, or null.
function iso_seconds(value) {
    let m = match(as_string(value), /^([0-9]{4})-([0-9]{2})-([0-9]{2})([T ]([0-9]{2}):([0-9]{2})(:([0-9]{2}))?)?[.0-9]*(Z|[+-][0-9]{2}:?[0-9]{2})?$/);
    if (m == null)
        return null;
    // A part the date leaves out is null or empty.
    let number = (value) => value == null || value == "" ? 0 : int(value, 10);
    let seconds = days_from_civil(number(m[1]), number(m[2]), number(m[3])) * 86400 +
        number(m[5]) * 3600 + number(m[6]) * 60 + number(m[8]);
    let zone = m[9] ?? "";
    if (zone != "" && zone != "Z") {
        let digits = replace(substr(zone, 1), ":", "");
        let offset = number(substr(digits, 0, 2)) * 3600 + number(substr(digits, 2, 2)) * 60;
        seconds += substr(zone, 0, 1) == "+" ? -offset : offset;
    }
    return seconds;
}

// { ok, outbounds, locations, failed, expires, error }
function fetch(source) {
    let parsed = parse_source(source);
    if (parsed == null)
        return { ok: false, error: "the SOTA key is not valid" };
    let headers = request_headers(parsed.key);
    let api_url = parsed.pinned ? parsed.api_url : auto_api_url();

    let listed = api_get(api_url, "/api/v1/public/connection/list", headers);
    if (!listed.ok && listed.transport && !parsed.pinned) {
        let moved = actualize_on_failure(api_url);
        if (moved != null) {
            api_url = moved;
            listed = api_get(api_url, "/api/v1/public/connection/list", headers);
        }
    }
    if (!listed.ok)
        return { ok: false, error: "failed to get the locations from " + api_url + ": " + listed.error };
    let gates = filter(gate_list(listed.data), (gate) => type(gate) == "object" && gate.id != null);
    if (length(gates) == 0)
        return { ok: false, error: "the account has no locations" };

    let outbounds = [];
    let names = {};
    let failed = [];
    let expires = null;
    let client_version = features.reality_client_version();
    for (let gate in gates) {
        let label = gate_label(gate);
        if (names[label])
            label += " (" + as_string(gate.id) + ")";
        names[label] = true;

        let connected = api_get(api_url, "/api/v1/public/connection/connect?gate_id=" + url_encode(gate.id), headers);
        let servers = connected.ok ? gate_outbounds(object_or_empty(connected.data).configuration, label) : [];
        if (length(servers) == 0) {
            push(failed, label + (connected.ok ? ": no server in its configuration" : ": " + connected.error));
            continue;
        }
        for (let server in set_reality_fingerprint(set_reality_client_version(servers, client_version)))
            push(outbounds, server);

        let until = iso_seconds(object_or_empty(connected.data).expiration_at);
        if (until != null && (expires == null || until < expires))
            expires = until;
    }
    if (length(outbounds) == 0)
        return { ok: false, error: "no location gave a server (" + join("; ", failed) + ")" };
    return { ok: true, outbounds, locations: length(gates) - length(failed), failed, expires };
}

function read_state(subscription) {
    return object_or_empty(common.read_json_file(state_path(subscription)));
}

function write_state(subscription, value) {
    return common.write_file_atomic(state_path(subscription), sprintf("%J\n", value));
}

function subscription_label(subscription) {
    let tag = connections.subscription_tag(subscription);
    let section = connections.section_display_name(common.option(subscription, "section", ""));
    return "SOTA subscription '" + (tag != "" ? tag : subscription[".name"]) + "'" +
        (section != "" ? " of section '" + section + "'" : "");
}

// The provider file must exist before the core starts: without servers it holds none.
function ensure_file(path) {
    if (fs.stat(path) != null)
        return true;
    return common.write_file_atomic(path, sprintf("%J\n", { outbounds: [] }));
}

function file_servers(path) {
    return length(array_or_empty(common.read_json_file(path)?.outbounds));
}

// Fetches one subscription and rewrites its file only when its servers changed, so the flash is
// written once per change and the core reloads them only then. A failure keeps the last servers.
// The core refuses a provider file without servers and may not look at it again, so the first
// servers of a running Forkop reload it when wake_core is set.
function refresh(subscription, wake_core) {
    let source = connections.subscription_source(subscription);
    let path = cache_path(subscription);
    let now = common.now_seconds();
    let label = subscription_label(subscription);
    let result = fetch(source);

    if (!result.ok) {
        ensure_file(path);
        // A section without servers yet, as after a boot before the WAN is up, tries every check.
        let servers = file_servers(path);
        write_state(subscription, { source, next: now + (servers > 0 ? RETRY_SECONDS : WORKER_CHECK_SECONDS), error: result.error });
        exec.log("warn", "Failed to update " + label + ": " + result.error);
        return { ok: false, error: result.error };
    }

    let text = sprintf("%J\n", { outbounds: result.outbounds });
    let changed = fs.readfile(path) != text;
    let had_servers = file_servers(path) > 0;
    if (changed && !common.write_file_atomic(path, text)) {
        write_state(subscription, { source, next: now + RETRY_SECONDS, error: "failed to write " + path });
        exec.log("error", "Failed to write the servers of " + label + " to " + path);
        return { ok: false, error: "failed to write " + path };
    }

    let next = now + REFRESH_SECONDS;
    if (result.expires != null && result.expires - EXPIRY_MARGIN_SECONDS > now + WORKER_CHECK_SECONDS &&
        result.expires - EXPIRY_MARGIN_SECONDS < next)
        next = result.expires - EXPIRY_MARGIN_SECONDS;
    write_state(subscription, { source, next, updated: now, locations: result.locations, failed: result.failed });

    if (length(result.failed) > 0)
        exec.log("warn", label + ": skipped " + join("; ", result.failed));
    if (changed)
        exec.log("info", "Updated " + label + ": " + result.locations + " location(s)");
    if (changed && !had_servers && wake_core)
        exec.background([ constants.FORKOP_SERVICE_INIT, "reload", "sota_servers" ]);
    return { ok: true, changed, locations: result.locations, failed: result.failed };
}

function due(subscription, now) {
    let state = read_state(subscription);
    return fs.stat(cache_path(subscription)) == null ||
        state.source != connections.subscription_source(subscription) ||
        int(state.next ?? 0) <= now;
}

// Removes the files of subscriptions that are gone.
function remove_orphans(items) {
    let kept = {};
    for (let subscription in items)
        kept[cache_path(subscription)] = true;
    for (let name in fs.lsdir(CACHE_DIR) ?? []) {
        let path = CACHE_DIR + "/" + name;
        if (match(name, /\.json$/) && !kept[path])
            fs.unlink(path);
    }
}

// Before the configuration is generated: every SOTA subscription gets its file, fetched now
// when there is none yet. Never fails the caller; a subscription that cannot be fetched starts
// without servers and is retried by the worker.
function prepare() {
    let items = subscriptions();
    remove_orphans(items);
    for (let subscription in items) {
        if (fs.stat(cache_path(subscription)) != null)
            continue;
        try {
            refresh(subscription);
        }
        catch (e) {
            exec.log("warn", "Failed to update " + subscription_label(subscription) + ": " + e.message);
        }
        ensure_file(cache_path(subscription));
    }
}

// The dashboard's "Update subscriptions": every SOTA subscription, now.
function refresh_all() {
    connections.load();
    let items = subscriptions();
    let updated = 0;
    let errors = [];
    for (let subscription in items) {
        let result = refresh(subscription, true);
        if (result.ok)
            updated++;
        else
            push(errors, subscription_label(subscription) + ": " + result.error);
    }
    if (length(errors) > 0)
        die(join("; ", errors));
    return { updated };
}

function worker_spec(items) {
    return {
        name: "forkop-sota",
        instance: "sota",
        command: [ constants.FORKOP_BIN, "sota_worker" ],
        env: { FORKOP_LIB: library.dir() },
        pid_file: "/var/run/forkop/sota.pid",
        data: items == null ? null : { subscriptions: map(items, (subscription) => subscription[".name"]) }
    };
}

function worker() {
    worker_process.announce(worker_spec());
    while (true) {
        connections.load();
        let items = subscriptions();
        try {
            actualize_periodically(items);
        }
        catch (e) {
            exec.log("warn", "Failed to ask sota-actualizer for the SOTA API address: " + e.message);
        }
        let now = common.now_seconds();
        for (let subscription in items) {
            if (!due(subscription, now))
                continue;
            try {
                refresh(subscription, true);
            }
            catch (e) {
                exec.log("warn", "Failed to update " + subscription_label(subscription) + ": " + e.message);
            }
        }
        sleep(WORKER_CHECK_SECONDS * 1000);
    }
}

function stop_worker() {
    return worker_process.stop(worker_spec());
}

function start_worker() {
    let items = subscriptions();
    if (length(items) == 0)
        return stop_worker();
    return worker_process.start(worker_spec(items));
}

function worker_current() {
    let spec = worker_spec(subscriptions());
    if (length(spec.data.subscriptions) == 0)
        return !worker_process.running(spec);
    return worker_process.current(spec);
}

// The sign-in requests go to wherever the API is now, found again once when it does not answer.
function account_api(path, body) {
    let api_url = auto_api_url();
    let answer = api_get(api_url, path, request_headers(null), body);
    if (!answer.ok && answer.transport) {
        let moved = actualize_on_failure(api_url);
        if (moved != null)
            answer = api_get(moved, path, request_headers(null), body);
    }
    if (!answer.ok)
        die("the SOTA API did not answer: " + answer.error);
    return object_or_empty(answer.data);
}

// A Telegram sign-in the page shows as a link: { login_session_id, deeplink }.
function login_start() {
    let data = account_api("/api/v1/public/auth/tg/start");
    if (as_string(data.login_session_id) == "" || as_string(data.deeplink) == "")
        die("the SOTA API gave no Telegram link");
    return { login_session_id: as_string(data.login_session_id), deeplink: as_string(data.deeplink) };
}

// { status, issued_key }: the key comes once the user confirmed in Telegram; the page stores it.
function login_poll(session_id) {
    session_id = as_string(session_id);
    if (session_id == "")
        die("no sign-in session");
    let data = account_api("/api/v1/public/auth/tg/complete", sprintf("%J", { login_session_id: session_id }));
    return { status: as_string(data.status), issued_key: as_string(data.issued_key) };
}

// The servers of a provider file by location: "🇫🇮 Finland 1" and "🇫🇮 Finland 2" are one, and
// the hops a server dials through are no choice of their own.
function group_locations(outbounds) {
    let hops = {};
    for (let outbound in outbounds)
        if (type(outbound?.detour) == "string")
            hops[outbound.detour] = true;
    let result = [];
    let by_name = {};
    for (let outbound in outbounds) {
        let tag = as_string(outbound?.tag);
        if (tag == "" || hops[tag])
            continue;
        let name = replace(tag, / [0-9]+$/, "");
        if (by_name[name] == null) {
            by_name[name] = { name, servers: [] };
            push(result, by_name[name]);
        }
        push(by_name[name].servers, tag);
    }
    return result;
}

// The locations of one subscription item from its last fetched servers.
function locations(subscription_id) {
    let path = cache_path({ ".name": as_string(subscription_id) });
    return { locations: group_locations(array_or_empty(common.read_json_file(path)?.outbounds)) };
}

return {
    SCHEME,
    DEFAULT_API_URL,
    CACHE_DIR,
    AUTO_API_URL_FILE,
    is_source,
    parse_source,
    valid_source,
    cache_path,
    subscriptions,
    gate_outbounds,
    set_reality_client_version,
    set_reality_fingerprint,
    gate_label,
    iso_seconds,
    valid_actualized_url,
    auto_api_url,
    fetch,
    refresh,
    prepare,
    refresh_all,
    worker,
    start_worker,
    stop_worker,
    worker_current,
    login_start,
    login_poll,
    group_locations,
    locations
};
