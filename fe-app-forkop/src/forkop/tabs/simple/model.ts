import { FORKOP_UCI_PACKAGE as PKG } from '../../../constants';
import { Forkop } from '../../types';

// The simple page drives one section with a SOTA key; everything else stays as the full page left it.
export const SOTA_SCHEME = 'sota://';
export const SOTA_SECTION_ID = 'sota';
export const BLOCKED_PRESET = 'ru_blocked_all';
// A Bypass section right above the SOTA one sends Russian services and zones direct.
export const RU_DIRECT_SECTION_ID = 'sota_ru_direct';
const RU_DIRECT_LISTS = ['ru_only'];
const RU_DIRECT_DOMAINS = '.ru\n.su\n.xn--p1ai';

export type RoutingMode = 'all' | 'except_ru' | 'blocked';

export interface SotaSetup {
  sectionId: string;
  subscriptionId: string | null;
  key: string;
}

function asList(value: unknown): string[] {
  if (Array.isArray(value)) return value.map(String).filter(Boolean);
  return value ? [String(value)] : [];
}

export function isSotaUrl(url: unknown) {
  return String(url ?? '')
    .trim()
    .toLowerCase()
    .startsWith(SOTA_SCHEME);
}

// The key part of sota://<key>?api=...#name.
export function sotaKey(url: string) {
  const rest = url.trim().slice(SOTA_SCHEME.length);
  const key = rest.split(/[?#]/)[0].replace(/\/+$/, '');
  try {
    return decodeURIComponent(key).trim();
  } catch (_e) {
    return key.trim();
  }
}

// A new key keeps the ?api= the old one was pinned to.
export function withKey(url: string, key: string) {
  const rest = isSotaUrl(url) ? url.trim().slice(SOTA_SCHEME.length) : '';
  const tail = rest.match(/[?#].*$/)?.[0] ?? '';
  return SOTA_SCHEME + encodeURIComponent(key.trim()) + tail;
}

export function maskKey(key: string) {
  return key.length > 8 ? `${key.slice(0, 8)}…` : key;
}

export function findSota(): SotaSetup | null {
  const subscriptions = uci.sections(PKG, 'subscription_url');
  for (const section of uci.sections(PKG, 'section')) {
    const item = subscriptions.find(
      (sub) => sub.section === section['.name'] && isSotaUrl(sub.url),
    );
    if (item) {
      return {
        sectionId: section['.name'],
        subscriptionId: item['.name'],
        key: sotaKey(String(item.url)),
      };
    }
  }
  // A signed-out SOTA section keeps its settings for the next sign-in.
  if (uci.get(PKG, SOTA_SECTION_ID)) {
    return { sectionId: SOTA_SECTION_ID, subscriptionId: null, key: '' };
  }
  return null;
}

export function signIn(key: string) {
  const found = findSota();
  if (found?.subscriptionId) {
    const url = String(uci.get(PKG, found.subscriptionId, 'url') ?? '');
    uci.set(PKG, found.subscriptionId, 'url', withKey(url, key));
    uci.set(PKG, found.sectionId, 'enabled', '1');
    return;
  }

  let sectionId = found?.sectionId;
  if (!sectionId) {
    sectionId = uci.add(PKG, 'section', SOTA_SECTION_ID) || SOTA_SECTION_ID;
    uci.set(PKG, sectionId, 'label', 'SOTA');
    uci.set(PKG, sectionId, 'action', 'connection');
    uci.set(PKG, sectionId, 'community_lists', [BLOCKED_PRESET]);
  }
  uci.set(PKG, sectionId, 'enabled', '1');

  const subscriptionId = uci.add(PKG, 'subscription_url');
  uci.set(PKG, subscriptionId, 'section', sectionId);
  uci.set(PKG, subscriptionId, 'url', withKey('', key));
  uci.set(PKG, subscriptionId, 'tag', 'sota');
  uci.set(PKG, subscriptionId, 'server_filter_mode', 'all');
}

export function signOut(setup: SotaSetup) {
  if (setup.subscriptionId) uci.remove(PKG, setup.subscriptionId);
  uci.set(PKG, setup.sectionId, 'enabled', '0');
}

// The location whose servers the subscription keeps, or '' when it keeps them all.
export function selectedLocation(
  subscriptionId: string,
  locations: Forkop.SotaLocation[],
) {
  if (uci.get(PKG, subscriptionId, 'server_filter_mode') !== 'include') {
    return '';
  }
  const kept = asList(uci.get(PKG, subscriptionId, 'include_outbounds'));
  return (
    locations.find(
      (location) =>
        location.servers.length === kept.length &&
        location.servers.every((server) => kept.includes(server)),
    )?.name ?? ''
  );
}

export function setLocation(
  subscriptionId: string,
  location: Forkop.SotaLocation | null,
) {
  uci.unset(PKG, subscriptionId, 'include_regex');
  if (!location) {
    uci.set(PKG, subscriptionId, 'server_filter_mode', 'all');
    uci.unset(PKG, subscriptionId, 'include_outbounds');
    return;
  }
  uci.set(PKG, subscriptionId, 'server_filter_mode', 'include');
  uci.set(PKG, subscriptionId, 'include_outbounds', [...location.servers]);
}

export function routingMode(sectionId: string): RoutingMode {
  if (!asList(uci.get(PKG, sectionId, 'fully_routed_ips')).length) {
    return 'blocked';
  }
  return uci.get(PKG, RU_DIRECT_SECTION_ID, 'enabled') === '1'
    ? 'except_ru'
    : 'all';
}

function setRuDirect(sectionId: string, enabled: boolean) {
  if (!uci.get(PKG, RU_DIRECT_SECTION_ID)) {
    if (!enabled) return;
    uci.add(PKG, 'section', RU_DIRECT_SECTION_ID);
    uci.set(PKG, RU_DIRECT_SECTION_ID, 'label', 'SOTA: Russia direct');
    uci.set(PKG, RU_DIRECT_SECTION_ID, 'action', 'bypass');
    uci.set(PKG, RU_DIRECT_SECTION_ID, 'community_lists', RU_DIRECT_LISTS);
    uci.set(PKG, RU_DIRECT_SECTION_ID, 'destinations', RU_DIRECT_DOMAINS);
  }
  if (enabled) {
    // Sections are checked from the top: a bypass below the SOTA section would never match.
    uci.move(PKG, RU_DIRECT_SECTION_ID, sectionId, false);
  }
  uci.set(PKG, RU_DIRECT_SECTION_ID, 'enabled', enabled ? '1' : '0');
}

// All traffic is every device of the LAN, without Russia also with the bypass above it;
// blocked services is the built-in list.
export function setRoutingMode(
  sectionId: string,
  mode: RoutingMode,
  lan: string | null,
) {
  if (mode !== 'blocked') {
    if (!lan) throw new Error(_('Cannot find the LAN subnet'));
    uci.set(PKG, sectionId, 'fully_routed_ips', [lan]);
    setRuDirect(sectionId, mode === 'except_ru');
    return;
  }
  setRuDirect(sectionId, false);
  uci.unset(PKG, sectionId, 'fully_routed_ips');
  if (!asList(uci.get(PKG, sectionId, 'community_lists')).length) {
    uci.set(PKG, sectionId, 'community_lists', [BLOCKED_PRESET]);
  }
}

function ipv4Number(value: string) {
  const parts = value.split('.');
  if (parts.length !== 4) return null;
  let result = 0;
  for (const part of parts) {
    if (!/^\d{1,3}$/.test(part) || Number(part) > 255) return null;
    result = result * 256 + Number(part);
  }
  return result;
}

function prefixOfMask(mask: string) {
  const value = ipv4Number(mask);
  if (value === null) return null;
  const bits = value.toString(2).padStart(32, '0');
  if (!/^1*0*$/.test(bits)) return null;
  const zero = bits.indexOf('0');
  return zero === -1 ? 32 : zero;
}

// network.lan as 192.168.1.1 with 255.255.255.0, or 192.168.1.1/24 → 192.168.1.0/24.
export function lanSubnet(ipaddr: unknown, netmask: unknown) {
  const first = asList(ipaddr)[0] ?? '';
  const [address, cidr] = first.split('/');
  const ip = ipv4Number(address ?? '');
  const prefix =
    cidr !== undefined
      ? /^\d+$/.test(cidr) && Number(cidr) <= 32
        ? Number(cidr)
        : null
      : prefixOfMask(String(asList(netmask)[0] ?? '255.255.255.0'));
  if (ip === null || prefix === null) return null;
  const size = 2 ** (32 - prefix);
  const network = Math.floor(ip / size) * size;
  const octets = [24, 16, 8, 0].map(
    (shift) => Math.floor(network / 2 ** shift) % 256,
  );
  return `${octets.join('.')}/${prefix}`;
}
