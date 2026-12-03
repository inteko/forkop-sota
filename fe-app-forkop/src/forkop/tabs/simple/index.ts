import { FORKOP_UCI_PACKAGE as PKG } from '../../../constants';
import { E } from '../../../helpers/element';
import { showToast } from '../../../helpers/showToast';
import { ForkopShellMethods } from '../../methods';
import { getLocalStorage } from '../../services/browserStorage.service';
import { Forkop } from '../../types';
import {
  RoutingMode,
  SotaSetup,
  findSota,
  lanSubnet,
  maskKey,
  routingMode,
  selectedLocation,
  setLocation,
  setRoutingMode,
  signIn,
  signOut,
} from './model';
import { styles } from './styles';

const ADVANCED_KEY = 'forkop.advanced';
const STATUS_POLL_MS = 2500;
const LOGIN_POLL_MS = 3000;
const LOGIN_POLL_MAX_MS = 5 * 60 * 1000;

export function isAdvancedMode() {
  return getLocalStorage()?.getItem(ADVANCED_KEY) === '1';
}

export function setAdvancedMode(advanced: boolean) {
  getLocalStorage()?.setItem(ADVANCED_KEY, advanced ? '1' : '0');
  location.reload();
}

type ServiceState = 'running' | 'stopped' | 'starting' | 'stopping';

interface PageState {
  setup: SotaSetup | null;
  locations: Forkop.SotaLocation[];
  location: string;
  mode: RoutingMode;
  service: ServiceState;
  working: boolean;
}

const state: PageState = {
  setup: null,
  locations: [],
  location: '',
  mode: 'blocked',
  service: 'stopped',
  working: false,
};

let root: HTMLElement | null = null;
let pollTimer: number | null = null;

function lan() {
  return lanSubnet(
    uci.get('network', 'lan', 'ipaddr'),
    uci.get('network', 'lan', 'netmask'),
  );
}

function appliedLocation() {
  const id = state.setup?.subscriptionId;
  return id ? selectedLocation(id, state.locations) : '';
}

// What the page shows differs from what the router runs.
function pendingChanges() {
  const setup = state.setup;
  if (!setup?.subscriptionId) return false;
  return (
    state.location !== appliedLocation() ||
    state.mode !== routingMode(setup.sectionId) ||
    uci.get(PKG, setup.sectionId, 'enabled') !== '1'
  );
}

function locationLabel(name: string) {
  return name || _('Automatic');
}

function modeNote(mode: RoutingMode) {
  if (mode === 'all') return _('all traffic');
  if (mode === 'except_ru') return _('all traffic except Russia');
  return _('blocked services');
}

function statusText() {
  if (!state.setup?.subscriptionId) return _('Not signed in.');
  if (state.service === 'starting') return _('Connecting…');
  if (state.service === 'stopping') return _('Disconnecting…');
  if (state.service === 'running') {
    return _('Connected · %s · %s').format(
      locationLabel(appliedLocation()),
      modeNote(routingMode(state.setup.sectionId)),
    );
  }
  return _('Disconnected.');
}

type ButtonAction = 'signin' | 'connect' | 'disconnect' | 'none';

function buttonState(): {
  title: string;
  action: ButtonAction;
  danger: boolean;
} {
  if (!state.setup?.subscriptionId) {
    return { title: _('Sign in'), action: 'signin', danger: false };
  }
  if (state.service === 'starting') {
    return { title: _('Connecting…'), action: 'none', danger: false };
  }
  if (state.service === 'stopping') {
    return { title: _('Disconnecting…'), action: 'none', danger: true };
  }
  if (state.service === 'running') {
    return pendingChanges()
      ? {
          title:
            state.location !== appliedLocation()
              ? _('Switch to %s').format(locationLabel(state.location))
              : _('Apply'),
          action: 'connect',
          danger: false,
        }
      : { title: _('Disconnect'), action: 'disconnect', danger: true };
  }
  return { title: _('Connect'), action: 'connect', danger: false };
}

async function commit() {
  await uci.save();
  await uci.apply(10);
}

function fail(message: string) {
  showToast(message, 'error', 5000);
}

async function refreshService() {
  const reply = await ForkopShellMethods.getUiState();
  if (!reply.success) return;
  const forkop = reply.data.service?.forkop;
  const busy = forkop?.busy;
  const action = reply.data.actions?.service?.find((item) => item.running);
  const busyAction = action?.action ?? busy;
  if (busyAction === 'stop') state.service = 'stopping';
  else if (busyAction) state.service = 'starting';
  else state.service = forkop?.running ? 'running' : 'stopped';
}

async function loadLocations() {
  const id = state.setup?.subscriptionId;
  if (!id) return;
  let reply = await ForkopShellMethods.sotaLocations(id);
  if (reply.success && !reply.data.locations.length) {
    await ForkopShellMethods.sotaRefresh();
    reply = await ForkopShellMethods.sotaLocations(id);
  }
  if (!reply.success) {
    fail(_('Could not load the countries: %s').format(reply.error));
    return;
  }
  state.locations = reply.data.locations;
  state.location = appliedLocation();
}

async function connect() {
  const setup = state.setup;
  if (!setup?.subscriptionId) return;
  setLocation(
    setup.subscriptionId,
    state.locations.find((item) => item.name === state.location) ?? null,
  );
  setRoutingMode(setup.sectionId, state.mode, lan());
  uci.set(PKG, setup.sectionId, 'enabled', '1');
  await commit();

  // A running service reloads on the commit itself.
  if (state.service !== 'running') {
    await ForkopShellMethods.enable();
    const started = await ForkopShellMethods.serviceActionStart('start');
    if (!started.success) throw new Error(started.error);
    state.service = 'starting';
  }
}

async function disconnect() {
  const stopped = await ForkopShellMethods.serviceActionStart('stop');
  if (!stopped.success) throw new Error(stopped.error);
  state.service = 'stopping';
  await ForkopShellMethods.disable();
}

async function saveKey(key: string) {
  signIn(key);
  await commit();
  state.setup = findSota();
  await loadLocations();
  update();
}

async function signOutAccount() {
  if (!state.setup || !window.confirm(_('Sign out and remove the SOTA key?'))) {
    return;
  }
  signOut(state.setup);
  await commit();
  state.setup = findSota();
  state.locations = [];
  state.location = '';
  update();
}

function openSignIn() {
  let timer: number | null = null;
  let stopped = false;
  const stop = () => {
    stopped = true;
    if (timer !== null) window.clearTimeout(timer);
  };
  const close = () => {
    stop();
    ui.hideModal();
  };

  const status = E('p', { class: 'fkp-simple__modal-status' }, '');
  const telegram = E(
    'p',
    { class: 'fkp-simple__telegram' },
    _('Preparing a Telegram link…'),
  );
  const keyInput = E('input', {
    type: 'text',
    class: 'cbi-input-text fkp-simple__key',
    placeholder: '00000000-0000-0000-0000-000000000000',
  });

  const useKey = (key: string) => {
    stop();
    status.textContent = _('Saving the key…');
    saveKey(key)
      .then(() => ui.hideModal())
      .catch((error) => {
        status.textContent = _('Could not save the key: %s').format(
          error instanceof Error ? error.message : String(error),
        );
      });
  };

  const poll = (sessionId: string, startedAt: number) => {
    if (stopped) return;
    if (Date.now() - startedAt > LOGIN_POLL_MAX_MS) {
      status.textContent = _(
        'The Telegram sign-in expired. Try again or use a key.',
      );
      return;
    }
    ForkopShellMethods.sotaLoginPoll(sessionId).then((reply) => {
      if (stopped) return;
      if (
        reply.success &&
        reply.data.issued_key &&
        reply.data.status !== 'expired'
      ) {
        useKey(reply.data.issued_key);
        return;
      }
      if (reply.success && reply.data.status === 'expired') {
        status.textContent = _(
          'The Telegram sign-in expired. Try again or use a key.',
        );
        return;
      }
      timer = window.setTimeout(
        () => poll(sessionId, startedAt),
        LOGIN_POLL_MS,
      );
    });
  };

  ui.showModal(_('Sign in to SOTA'), [
    E('h4', {}, _('Option 1: Telegram')),
    E(
      'p',
      {},
      _('Open the link on a device with Telegram and confirm the sign-in.'),
    ),
    telegram,
    E('hr'),
    E('h4', {}, _('Option 2: access key')),
    E('p', {}, _('Paste the access key you were given:')),
    keyInput,
    E('div', { class: 'right' }, [
      E(
        'button',
        {
          class: 'cbi-button cbi-button-apply',
          click: () => {
            const key = keyInput.value.trim();
            if (!/^[A-Za-z0-9._~+=-]{8,256}$/.test(key)) {
              status.textContent = _('Enter a valid access key.');
              return;
            }
            useKey(key);
          },
        },
        _('Use key'),
      ),
    ]),
    status,
    E('div', { class: 'right' }, [
      E('button', { class: 'cbi-button', click: close }, _('Close')),
    ]),
  ]);

  ForkopShellMethods.sotaLoginStart().then((reply) => {
    if (stopped) return;
    if (!reply.success) {
      telegram.textContent = _(
        'Telegram sign-in is unavailable right now. Use an access key below.',
      );
      return;
    }
    telegram.replaceChildren(
      E(
        'a',
        {
          class: 'cbi-button cbi-button-action',
          href: reply.data.deeplink,
          target: '_blank',
          rel: 'noopener',
        },
        _('Open in Telegram'),
      ),
    );
    poll(reply.data.login_session_id, Date.now());
  });
}

async function runAction(action: ButtonAction) {
  if (action === 'signin') {
    openSignIn();
    return;
  }
  if (action === 'none' || state.working) return;
  state.working = true;
  update();
  try {
    if (action === 'connect') await connect();
    else await disconnect();
  } catch (error) {
    fail(error instanceof Error ? error.message : String(error));
  } finally {
    state.working = false;
    await refreshService();
    update();
  }
}

function row(title: string, field: Node | string, name: string) {
  return E('div', { class: `cbi-value fkp-simple__row fkp-simple__${name}` }, [
    E('label', { class: 'cbi-value-title' }, title),
    E('div', { class: 'cbi-value-field' }, [field]),
  ]);
}

function select(
  options: Array<[string, string]>,
  value: string,
  onChange: (value: string) => void,
  disabled: boolean,
) {
  const node = E(
    'select',
    { class: 'cbi-input-select', disabled: disabled ? '' : undefined },
    options.map(([key, label]) =>
      E(
        'option',
        { value: key, selected: key === value ? '' : undefined },
        label,
      ),
    ),
  );
  node.addEventListener('change', () => onChange(node.value));
  return node;
}

function render() {
  const setup = state.setup;
  const signedIn = !!setup?.subscriptionId;
  const button = buttonState();

  const account = signedIn
    ? E('span', {}, [
        _('Linked (key: %s)').format(maskKey(setup!.key)),
        ' ',
        E(
          'a',
          {
            href: '#',
            click: (event: MouseEvent) => {
              event.preventDefault();
              void signOutAccount().catch((error) => fail(String(error)));
            },
          },
          _('Sign out'),
        ),
      ])
    : _('Not linked');

  const countries = select(
    [
      ['', locationLabel('')],
      ...state.locations.map((item): [string, string] => [
        item.name,
        item.name,
      ]),
    ],
    state.location,
    (value) => {
      state.location = value;
      update();
    },
    !signedIn,
  );

  const modes = select(
    [
      ['all', _('All traffic')],
      ['except_ru', _('All traffic except Russia')],
      ['blocked', _('Blocked services')],
    ],
    state.mode,
    (value) => {
      state.mode = value as RoutingMode;
      update();
    },
    !signedIn,
  );

  const action = E(
    'button',
    {
      class: `cbi-button fkp-simple__action ${button.danger ? 'cbi-button-remove' : 'cbi-button-apply'}`,
      disabled: state.working || button.action === 'none' ? '' : undefined,
      click: () => void runAction(button.action),
    },
    button.title,
  );

  return E('div', { class: 'fkp-simple' }, [
    row(_('Account'), account, 'account'),
    row(_('Country'), countries, 'country'),
    row(_('Routing mode'), modes, 'mode'),
    E('div', { class: 'fkp-simple__action-row' }, [action]),
    row(_('Status'), statusText(), 'status'),
    E('div', { class: 'fkp-simple__advanced' }, [
      E(
        'a',
        {
          href: '#',
          click: (event: MouseEvent) => {
            event.preventDefault();
            setAdvancedMode(true);
          },
        },
        _('Advanced mode'),
      ),
    ]),
  ]);
}

function update() {
  root?.replaceChildren(render());
}

function startPolling() {
  if (pollTimer !== null) window.clearInterval(pollTimer);
  pollTimer = window.setInterval(() => {
    if (state.working) return;
    const before = state.service;
    // Redrawing would close a list the user has open, so only a new state redraws.
    void refreshService().then(() => {
      if (state.service !== before && !root?.contains(document.activeElement)) {
        update();
      }
    });
  }, STATUS_POLL_MS);
}

export async function renderSimplePage() {
  if (!document.getElementById('fkp-simple-styles')) {
    document.head.appendChild(E('style', { id: 'fkp-simple-styles' }, styles));
  }
  await uci.load([PKG, 'network']);
  state.setup = findSota();
  state.mode = state.setup ? routingMode(state.setup.sectionId) : 'blocked';
  await Promise.all([loadLocations(), refreshService()]);

  root = E('div', {}, [render()]);
  startPolling();
  return E('div', { class: 'fkp-simple-page' }, [
    E('h2', {}, 'SOTA Connect'),
    root,
  ]);
}
