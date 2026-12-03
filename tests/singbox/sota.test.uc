let t = require("t");
let fixture = require("fixture");
let q = require("sbconfig");
let generator = require("singbox.generator");
let sota = require("singbox.sota");

const KEY = "0f8fad5b-d9cb-469f-a165-70867728950e";

t.test("a SOTA source names its key and, optionally, its API address", () => {
    t.eq(sota.parse_source("sota://" + KEY), { key: KEY, api_url: "https://sota.ac", pinned: false });
    t.eq(sota.parse_source("  SOTA://" + KEY + "/  "), { key: KEY, api_url: "https://sota.ac", pinned: false }, "case and a trailing slash do not matter");
    t.eq(sota.parse_source("sota://" + KEY + "?api=https%3A%2F%2Fapi.example.com%2F"), { key: KEY, api_url: "https://api.example.com", pinned: true });
    t.eq(sota.parse_source("sota://" + KEY + "?api=https://api.example.com#Name"), { key: KEY, api_url: "https://api.example.com", pinned: true });
    let long_key = "";
    for (let i = 0; i < 256; i++)
        long_key += "a";
    t.eq(sota.valid_source("sota://" + long_key), true, "a key of 256 characters");
    for (let value in [ "sota://", "sota://short", "sota://two words here", "sota://" + long_key + "a", "sota://" + KEY + "?api=ftp://example.com", "https://example.com", "/etc/forkop/x" ])
        t.eq(sota.valid_source(value), false, value);
});

t.test("only a bare https address from sota-actualizer is taken", () => {
    for (let value in [ "https://5gswag.com", "https://api.example.org" ])
        t.eq(sota.valid_actualized_url(value), true, value);
    for (let value in [ "http://example.com", "https://", "https://.example.com", "https://-example.com", "https://example.com/path", "https://example.com:8443", "https://ex ample.com", null ])
        t.eq(sota.valid_actualized_url(value), false, "" + value);
});

t.test("each location's proxy outbound becomes one server named after the location", () => {
    let configuration = {
        outbounds: [
            { type: "vless", tag: "proxy", server: "de.example.com", server_port: 443, uuid: "u", domain_resolver: "dns-remote" },
            { type: "direct", tag: "direct" },
            { type: "block", tag: "block" }
        ]
    };
    let servers = sota.gate_outbounds(configuration, "🇩🇪 Germany");
    t.eq(length(servers), 1);
    t.eq([ servers[0].tag, servers[0].type, servers[0].server, servers[0].domain_resolver ], [ "🇩🇪 Germany", "vless", "de.example.com", null ]);
    t.eq(configuration.outbounds[0].tag, "proxy", "the location's configuration is left as it was");
});

t.test("a group of servers becomes numbered servers and a chain keeps its hops", () => {
    let group = sota.gate_outbounds({
        outbounds: [
            { type: "urltest", tag: "proxy", outbounds: [ "a", "b", "direct" ] },
            { type: "trojan", tag: "a", server: "a.example.com" },
            { type: "hysteria2", tag: "b", server: "b.example.com" },
            { type: "direct", tag: "direct" }
        ]
    }, "NL");
    t.eq(q.tags(group), [ "NL 1", "NL 2" ]);

    let reality_last = sota.gate_outbounds({
        outbounds: [
            { type: "urltest", tag: "proxy", outbounds: [ "a", "b" ] },
            { type: "vless", tag: "a", server: "a.example.com", tls: { enabled: true, reality: { enabled: true } } },
            { type: "hysteria2", tag: "b", server: "b.example.com", tls: { enabled: true } }
        ]
    }, "FI");
    t.eq(q.tags(reality_last), [ "FI 2", "FI 1" ], "a REALITY server keeps its number but goes last");

    sota.set_reality_client_version(reality_last, false);
    t.eq(reality_last[1].tls.reality.client_version, null, "a core without the option gets none");
    sota.set_reality_client_version(reality_last, true);
    t.eq([ reality_last[0].tls.reality, reality_last[1].tls.reality.client_version ], [ null, "1.8.1" ],
        "only a REALITY server gets the client version SOTA lets in");

    let fingerprinted = sota.set_reality_fingerprint([
        { tag: "a", tls: { reality: { enabled: true }, utls: { enabled: true, fingerprint: "qq" } } },
        { tag: "b", tls: { reality: { enabled: true }, utls: { enabled: true, fingerprint: "chrome" } } },
        { tag: "c", tls: { utls: { enabled: true, fingerprint: "qq" } } },
        { tag: "d", tls: { reality: { enabled: true } } }
    ]);
    t.eq(map(fingerprinted, (outbound) => outbound.tls.utls?.fingerprint), [ "firefox", "chrome", "qq", null ],
        "only a REALITY fingerprint without an X25519MLKEM768 key share is replaced");

    let chain = sota.gate_outbounds({
        outbounds: [
            { type: "vless", tag: "proxy", server: "exit.example.com", detour: "entry" },
            { type: "shadowsocks", tag: "entry", server: "entry.example.com", detour: "direct" },
            { type: "direct", tag: "direct" }
        ]
    }, "US");
    t.eq(q.tags(chain), [ "US", "US · entry" ]);
    t.eq([ chain[0].detour, chain[1].detour ], [ "US · entry", null ], "a hop to direct is dropped");

    t.eq(sota.gate_outbounds({ outbounds: [ { type: "direct", tag: "direct" } ] }, "X"), [], "no proxy, no server");
    t.eq(sota.gate_outbounds(null, "X"), []);
});

t.test("a location is named by its flag and name", () => {
    t.eq(sota.gate_label({ id: 3, name: "Germany", emoji: "🇩🇪" }), "🇩🇪 Germany");
    t.eq(sota.gate_label({ id: 3, name: "🇩🇪 Germany", emoji: "🇩🇪" }), "🇩🇪 Germany");
    t.eq(sota.gate_label({ id: 7 }), "#7");
});

t.test("expiry dates are read as ISO 8601", () => {
    t.eq(sota.iso_seconds("1970-01-01T00:00:00Z"), 0);
    t.eq(sota.iso_seconds("2026-12-02T10:30:00Z"), 1796207400);
    t.eq(sota.iso_seconds("2026-12-02T13:30:00+03:00"), 1796207400);
    t.eq(sota.iso_seconds("2026-12-02T10:30:00.123456"), 1796207400);
    t.eq(sota.iso_seconds("2026-12-02"), 1796169600);
    t.eq(sota.iso_seconds("soon"), null);
    t.eq(sota.iso_seconds(null), null);
});

t.test("a SOTA subscription becomes a local provider reading the file Forkop keeps", () => {
    fixture.seed({
        settings: { dns_server: [ "1.1.1.1" ], bootstrap_dns_server: [ "1.1.1.1" ] },
        section: [ { ".name": "proxy", enabled: "1", action: "connection" } ],
        subscription_url: [ {
            ".name": "source_sota", section: "proxy", url: "sota://" + KEY, tag: "sota",
            header: [ "X-HWID: ignored" ], server_filter_mode: "include", include_regex: "Germany"
        } ]
    });
    let provider = q.provider(generator.build({ service_address: "127.0.0.1" }), "proxy/sota");
    t.eq([ provider.type, provider.path ], [ "local", sota.CACHE_DIR + "/source_sota.json" ]);
    t.eq([ provider.url, provider.headers, provider.update_interval ], [ null, null, null ], "the key never reaches the core");
    t.eq(provider.include, "(?:(?:Germany))");
});

t.test("the servers of a file are grouped by location, without the hops they dial through", () => {
    let grouped = sota.group_locations([
        { tag: "🇫🇮 Finland 2", type: "hysteria2" },
        { tag: "🇫🇮 Finland 1", type: "vless", detour: "hop" },
        { tag: "hop", type: "vless" },
        { tag: "🇷🇺 Russia", type: "vless" },
        { tag: "🚀 Best server 1", type: "vless" },
        { type: "vless" }
    ]);
    t.eq(grouped, [
        { name: "🇫🇮 Finland", servers: [ "🇫🇮 Finland 2", "🇫🇮 Finland 1" ] },
        { name: "🇷🇺 Russia", servers: [ "🇷🇺 Russia" ] },
        { name: "🚀 Best server", servers: [ "🚀 Best server 1" ] }
    ]);
    t.eq(sota.locations("no_such_item"), { locations: [] }, "a subscription not fetched yet has none");
});

t.done();
