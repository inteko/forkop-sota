import { beforeEach, describe, expect, it } from 'vitest';

import { installUciStub } from '../../../../helpers/tests/luciStubs';
import {
  findSota,
  lanSubnet,
  routingMode,
  selectedLocation,
  setLocation,
  setRoutingMode,
  signIn,
  signOut,
  sotaKey,
  withKey,
} from '../model';

const KEY = '0f8fad5b-d9cb-469f-a165-70867728950e';
const FINLAND = {
  name: '🇫🇮 Finland',
  servers: ['🇫🇮 Finland 2', '🇫🇮 Finland 1'],
};
const RUSSIA = { name: '🇷🇺 Russia', servers: ['🇷🇺 Russia'] };

let uci: ReturnType<typeof installUciStub>;

describe('the simple SOTA page model', () => {
  beforeEach(() => {
    uci = installUciStub({});
  });

  it('reads and replaces a key, keeping a pinned API address', () => {
    expect(sotaKey(`sota://${KEY}?api=https://x.example#Name`)).toBe(KEY);
    expect(withKey('sota://old?api=https://x.example', KEY)).toBe(
      `sota://${KEY}?api=https://x.example`,
    );
    expect(withKey('', KEY)).toBe(`sota://${KEY}`);
  });

  it('finds the section that holds a SOTA key', () => {
    uci = installUciStub({
      other: { '.type': 'section', action: 'connection' },
      mine: { '.type': 'section', action: 'connection' },
      link: { '.type': 'subscription_url', section: 'other', url: 'https://x' },
      sub: {
        '.type': 'subscription_url',
        section: 'mine',
        url: `sota://${KEY}`,
      },
    });
    expect(findSota()).toEqual({
      sectionId: 'mine',
      subscriptionId: 'sub',
      key: KEY,
    });
  });

  it('signs in with a new section using the blocked list, and out again keeping it', () => {
    signIn(KEY);
    const setup = findSota()!;
    expect(uci.get('forkop', setup.sectionId)).toMatchObject({
      action: 'connection',
      enabled: '1',
      community_lists: ['ru_blocked_all'],
    });
    expect(uci.get('forkop', setup.subscriptionId!)).toMatchObject({
      section: setup.sectionId,
      url: `sota://${KEY}`,
      server_filter_mode: 'all',
    });

    signOut(setup);
    expect(uci.get('forkop', setup.subscriptionId!)).toBeNull();
    expect(uci.get('forkop', setup.sectionId, 'enabled')).toBe('0');
  });

  it('keeps the servers of one location, or all of them', () => {
    uci = installUciStub({
      sub: { '.type': 'subscription_url', include_regex: 'x' },
    });
    expect(selectedLocation('sub', [FINLAND, RUSSIA])).toBe('');

    setLocation('sub', FINLAND);
    expect(uci.get('forkop', 'sub')).toMatchObject({
      server_filter_mode: 'include',
      include_outbounds: FINLAND.servers,
    });
    expect(uci.get('forkop', 'sub', 'include_regex')).toBeNull();
    expect(selectedLocation('sub', [RUSSIA, FINLAND])).toBe(FINLAND.name);

    setLocation('sub', null);
    expect(uci.get('forkop', 'sub', 'server_filter_mode')).toBe('all');
    expect(selectedLocation('sub', [FINLAND])).toBe('');
  });

  it('routes all LAN traffic or only the blocked list', () => {
    uci = installUciStub({ s: { '.type': 'section' } });
    setRoutingMode('s', 'all', '192.168.1.0/24');
    expect(routingMode('s')).toBe('all');
    expect(uci.get('forkop', 's', 'fully_routed_ips')).toEqual([
      '192.168.1.0/24',
    ]);

    setRoutingMode('s', 'blocked', null);
    expect(routingMode('s')).toBe('blocked');
    expect(uci.get('forkop', 's', 'community_lists')).toEqual([
      'ru_blocked_all',
    ]);

    uci.set('forkop', 's', 'community_lists', ['youtube']);
    setRoutingMode('s', 'blocked', null);
    expect(uci.get('forkop', 's', 'community_lists')).toEqual(['youtube']);
    expect(() => setRoutingMode('s', 'all', null)).toThrow();
  });

  it('sends Russia direct through a bypass above the SOTA section', () => {
    uci = installUciStub({ s: { '.type': 'section' } });
    const moves: unknown[] = [];
    Object.assign(uci, {
      // LuCI names a section it is given a name for; the stub numbers them.
      add: (_pkg: string, type: string, name: string) => {
        (uci.values as Record<string, object>)[name] = {
          '.name': name,
          '.type': type,
        };
        return name;
      },
      move: (...args: unknown[]) => moves.push(args.slice(1)),
    });

    setRoutingMode('s', 'except_ru', '192.168.1.0/24');
    expect(routingMode('s')).toBe('except_ru');
    expect(uci.get('forkop', 'sota_ru_direct')).toMatchObject({
      '.type': 'section',
      action: 'bypass',
      enabled: '1',
      community_lists: ['ru_only'],
    });
    expect(moves).toEqual([['sota_ru_direct', 's', false]]);

    setRoutingMode('s', 'all', '192.168.1.0/24');
    expect(routingMode('s')).toBe('all');
    expect(uci.get('forkop', 'sota_ru_direct', 'enabled')).toBe('0');

    setRoutingMode('s', 'blocked', null);
    expect(routingMode('s')).toBe('blocked');
    expect(uci.get('forkop', 'sota_ru_direct', 'enabled')).toBe('0');
  });

  it('finds the LAN subnet from either form of network.lan', () => {
    expect(lanSubnet('192.168.1.1', '255.255.255.0')).toBe('192.168.1.0/24');
    expect(lanSubnet(['10.1.2.3/16'], null)).toBe('10.1.0.0/16');
    expect(lanSubnet('192.168.1.1', null)).toBe('192.168.1.0/24');
    expect(lanSubnet('192.168.1.1', '255.0.255.0')).toBeNull();
    expect(lanSubnet('', null)).toBeNull();
  });
});
