import { fromBase64Url, utf8Decode } from '../crypto/CryptoPrimitives';

export const PAIRING_OFFER_VERSION = 2;
export const PAIRING_CODE_MAX_CHARACTERS = 128 * 1024;
export const PAIRING_INPUT_MAX_CHARACTERS = PAIRING_CODE_MAX_CHARACTERS + 1024;
export const PAIRING_ENDPOINT_MAX_CHARACTERS = 16 * 1024;
export const PAIRING_DEVICE_TOKEN_MAX_CHARACTERS = 64 * 1024;
export const PAIRING_PUBLIC_KEY_MAX_CHARACTERS = 4 * 1024;

export interface PairingRelayInfo {
  v: number;
  directorUrl: string;
  cellUrl: string;
  assignmentEpoch: number;
  relayHostId: string;
  inviteToken: string;
  e2eeFraming: number;
  inviteExpiresAt: number;
}

export interface PairingHostDescriptor {
  machineName?: string;
  platform?: string;
  appVersion?: string;
}

export interface PairingOffer {
  v: number;
  endpoint: string;
  deviceToken: string;
  publicKeyB64: string;
  pairedDeviceId?: string;
  scope?: string;
  hostDescriptor?: PairingHostDescriptor;
  relay?: PairingRelayInfo;
}

function extractCodeFromInput(rawInput: string): string {
  const trimmed = rawInput.trim();
  if (trimmed.length === 0) {
    throw new Error('Pairing code is empty');
  }
  if (trimmed.length > PAIRING_INPUT_MAX_CHARACTERS) {
    throw new Error('Pairing input exceeds maximum allowed length');
  }

  const lower = trimmed.toLowerCase();
  if (lower.startsWith('orca://')) {
    const rest = trimmed.slice('orca://'.length);
    const qIdx = rest.indexOf('?');
    const hIdx = rest.indexOf('#');
    let authorityEnd = rest.length;
    if (qIdx >= 0 && qIdx < authorityEnd) {
      authorityEnd = qIdx;
    }
    if (hIdx >= 0 && hIdx < authorityEnd) {
      authorityEnd = hIdx;
    }
    const authorityAndPath = rest.slice(0, authorityEnd).toLowerCase();
    if (authorityAndPath !== 'pair' && authorityAndPath !== 'pair/') {
      throw new Error('Invalid orca:// pairing link host or path');
    }

    // Query ?code= takes precedence over #fragment
    if (qIdx >= 0) {
      const queryEnd = hIdx >= 0 && hIdx > qIdx ? hIdx : rest.length;
      const query = rest.slice(qIdx + 1, queryEnd);
      const pairs = query.split('&');
      for (let i = 0; i < pairs.length; i++) {
        const eq = pairs[i].indexOf('=');
        if (eq > 0) {
          const k = decodeURIComponent(pairs[i].slice(0, eq));
          if (k === 'code') {
            const val = decodeURIComponent(pairs[i].slice(eq + 1));
            if (val.length > 0) {
              return val;
            }
          }
        }
      }
    }

    if (hIdx >= 0) {
      const frag = decodeURIComponent(rest.slice(hIdx + 1));
      if (frag.length > 0) {
        return frag;
      }
    }
    throw new Error('Pairing link does not contain a code parameter');
  }

  return trimmed;
}

export function parsePairingCode(input: string): PairingOffer {
  const code = extractCodeFromInput(input);
  if (code.length > PAIRING_CODE_MAX_CHARACTERS) {
    throw new Error('Pairing code exceeds maximum length');
  }

  let jsonText: string;
  try {
    const bytes = fromBase64Url(code);
    jsonText = utf8Decode(bytes);
  } catch (e) {
    throw new Error(`Invalid pairing code encoding: ${(e as Error).message}`);
  }

  let parsed: Record<string, Object>;
  try {
    parsed = JSON.parse(jsonText) as Record<string, Object>;
  } catch (e) {
    throw new Error('Pairing code payload is not valid JSON');
  }

  if (!parsed || typeof parsed !== 'object') {
    throw new Error('Pairing code payload must be an object');
  }

  const v = parsed['v'] as number;
  if (v !== PAIRING_OFFER_VERSION) {
    throw new Error(`Unsupported pairing offer version: ${v}`);
  }

  const endpoint = parsed['endpoint'] as string;
  const deviceToken = parsed['deviceToken'] as string;
  const publicKeyB64 = parsed['publicKeyB64'] as string;

  if (typeof endpoint !== 'string' || endpoint.length === 0 || endpoint.length > PAIRING_ENDPOINT_MAX_CHARACTERS) {
    throw new Error('Invalid pairing endpoint');
  }
  if (!endpoint.startsWith('ws://') && !endpoint.startsWith('wss://')) {
    throw new Error('Pairing endpoint must use ws:// or wss://');
  }
  if (typeof deviceToken !== 'string' || deviceToken.length === 0 || deviceToken.length > PAIRING_DEVICE_TOKEN_MAX_CHARACTERS) {
    throw new Error('Invalid pairing deviceToken');
  }
  if (typeof publicKeyB64 !== 'string' || publicKeyB64.length === 0 || publicKeyB64.length > PAIRING_PUBLIC_KEY_MAX_CHARACTERS) {
    throw new Error('Invalid pairing publicKeyB64');
  }

  const offer: PairingOffer = {
    v,
    endpoint,
    deviceToken,
    publicKeyB64
  };

  if (typeof parsed['pairedDeviceId'] === 'string') {
    offer.pairedDeviceId = parsed['pairedDeviceId'] as string;
  }
  if (typeof parsed['scope'] === 'string') {
    offer.scope = parsed['scope'] as string;
  }
  if (parsed['hostDescriptor'] && typeof parsed['hostDescriptor'] === 'object') {
    const desc = parsed['hostDescriptor'] as Record<string, Object>;
    offer.hostDescriptor = {
      machineName: typeof desc['machineName'] === 'string' ? (desc['machineName'] as string) : undefined,
      platform: typeof desc['platform'] === 'string' ? (desc['platform'] as string) : undefined,
      appVersion: typeof desc['appVersion'] === 'string' ? (desc['appVersion'] as string) : undefined
    };
  }
  if (parsed['relay'] && typeof parsed['relay'] === 'object') {
    const r = parsed['relay'] as Record<string, Object>;
    if (
      r['v'] === 1 &&
      typeof r['directorUrl'] === 'string' &&
      typeof r['cellUrl'] === 'string' &&
      typeof r['relayHostId'] === 'string' &&
      typeof r['inviteToken'] === 'string'
    ) {
      offer.relay = {
        v: 1,
        directorUrl: r['directorUrl'] as string,
        cellUrl: r['cellUrl'] as string,
        assignmentEpoch: typeof r['assignmentEpoch'] === 'number' ? (r['assignmentEpoch'] as number) : 0,
        relayHostId: r['relayHostId'] as string,
        inviteToken: r['inviteToken'] as string,
        e2eeFraming: typeof r['e2eeFraming'] === 'number' ? (r['e2eeFraming'] as number) : 2,
        inviteExpiresAt: typeof r['inviteExpiresAt'] === 'number' ? (r['inviteExpiresAt'] as number) : 0
      };
    }
  }

  return offer;
}
