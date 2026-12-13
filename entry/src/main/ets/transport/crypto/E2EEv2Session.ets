import nacl, { BoxKeyPair, SignKeyPair } from '../../libs/nacl-fast';
import {
  bytesEqual,
  concatBytes,
  ensureNaclPrng,
  fromBase64,
  gunzipBounded,
  hkdfSha256,
  randomBytes,
  sha256,
  toBase64,
  uint32be,
  uint64be,
  utf8Decode,
  utf8Encode
} from './CryptoPrimitives';

export const E2EE_PROTOCOL_VERSION = 2;
export const COMPRESSED_FRAME_KIND = 0x7a;
export const MAX_OUTBOUND_TEXT_BYTES = 4 * 1024 * 1024;
export const MAX_OUTBOUND_BINARY_BYTES = 8 * 1024 * 1024;

export interface E2EEContext {
  protocol: string;
  initiator: string;
  responder: string;
  transport: 'direct' | 'relay';
  relayHostId?: string;
}

export interface E2EEHelloCapabilities {
  framing: number[];
  payloadKinds: string[];
}

export interface E2EEHelloMessage {
  type: 'e2ee_hello';
  v: number;
  clientPublicKeyB64: string;
  clientNonceB64: string;
  capabilities: E2EEHelloCapabilities;
  context: E2EEContext;
}

export interface E2EEReadySelection {
  framing: number;
  payloadKinds: string[];
  cipher?: string;
}

export interface E2EEReadyMessage {
  type: 'e2ee_ready';
  v: number;
  desktopPublicKeyB64: string;
  clientNonceB64: string;
  desktopNonceB64: string;
  selection: E2EEReadySelection;
  context: E2EEContext;
}

export interface UnpackedCompressedFrame {
  kind: 'text' | 'binary';
  bytes: Uint8Array;
}

export interface DeviceKeyPairRecord {
  publicKeyB64: string;
  secretKeyB64: string;
}

function encodeNamedField(name: string, value: Uint8Array): Uint8Array {
  const nameBytes = utf8Encode(name);
  return concatBytes([uint32be(nameBytes.length), nameBytes, uint32be(value.length), value]);
}

function encodeNumberList(values: number[]): Uint8Array {
  const parts: Uint8Array[] = [uint32be(values.length)];
  for (let i = 0; i < values.length; i++) {
    parts.push(uint32be(values[i]));
  }
  return concatBytes(parts);
}

function encodeStringList(values: string[]): Uint8Array {
  const parts: Uint8Array[] = [uint32be(values.length)];
  for (let i = 0; i < values.length; i++) {
    const encoded = utf8Encode(values[i]);
    parts.push(uint32be(encoded.length));
    parts.push(encoded);
  }
  return concatBytes(parts);
}

export function generateEd25519DeviceKeyPair(): DeviceKeyPairRecord {
  ensureNaclPrng();
  const seed = randomBytes(32);
  const kp: SignKeyPair = nacl.sign.keyPair.fromSeed(seed);
  return {
    publicKeyB64: toBase64(kp.publicKey),
    secretKeyB64: toBase64(kp.secretKey)
  };
}

export function encodeDeviceProofMessage(purpose: 'register' | 'auth', transcriptHash: Uint8Array): Uint8Array {
  const prefix = utf8Encode(`orca-device-proof/v1\0${purpose}\0`);
  return concatBytes([prefix, transcriptHash]);
}

export function signDeviceProof(
  purpose: 'register' | 'auth',
  transcriptHash: Uint8Array,
  secretKeyB64: string
): string {
  ensureNaclPrng();
  const message = encodeDeviceProofMessage(purpose, transcriptHash);
  const secretKey = fromBase64(secretKeyB64);
  const sig = nacl.sign.detached(message, secretKey);
  return toBase64(sig);
}

export function tryUnpackCompressedFrame(bytes: Uint8Array): UnpackedCompressedFrame | null {
  if (bytes.byteLength < 6 || bytes[0] !== COMPRESSED_FRAME_KIND) {
    return null;
  }
  const payloadKindByte = bytes[1];
  let kind: 'text' | 'binary';
  let maxBytes: number;
  if (payloadKindByte === 1) {
    kind = 'text';
    maxBytes = MAX_OUTBOUND_TEXT_BYTES;
  } else if (payloadKindByte === 2) {
    kind = 'binary';
    maxBytes = MAX_OUTBOUND_BINARY_BYTES;
  } else {
    return null;
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const inflatedLen = view.getUint32(2, true);
  if (inflatedLen > maxBytes) {
    throw new Error(`Compressed frame inflated length ${inflatedLen} exceeds limit ${maxBytes}`);
  }
  const compressed = bytes.subarray(6);
  const inflated = gunzipBounded(compressed, inflatedLen + 1);
  if (inflated.byteLength !== inflatedLen) {
    throw new Error(`Compressed frame length mismatch: expected ${inflatedLen}, got ${inflated.byteLength}`);
  }
  return { kind, bytes: inflated };
}

export class E2EEv2ClientSession {
  private readonly ephemeralKeyPair: BoxKeyPair;
  private readonly clientNonce: Uint8Array;
  private readonly context: E2EEContext;
  private readonly helloMessage: E2EEHelloMessage;

  private mobileToDesktopKey: Uint8Array | null = null;
  private desktopToMobileKey: Uint8Array | null = null;
  private sessionId: Uint8Array | null = null;
  private transcriptHash: Uint8Array | null = null;
  private transcriptHashB64: string = '';

  private outboundCounter: bigint = 0n;
  private inboundCounter: bigint = 0n;

  constructor(transport: 'direct' | 'relay', relayHostId?: string) {
    ensureNaclPrng();
    this.ephemeralKeyPair = nacl.box.keyPair();
    this.clientNonce = randomBytes(32);
    this.context = transport === 'relay' && relayHostId
      ? {
          protocol: 'orca-mobile-e2ee',
          initiator: 'mobile',
          responder: 'desktop',
          transport: 'relay',
          relayHostId
        }
      : {
          protocol: 'orca-mobile-e2ee',
          initiator: 'mobile',
          responder: 'desktop',
          transport: 'direct'
        };
    this.helloMessage = {
      type: 'e2ee_hello',
      v: E2EE_PROTOCOL_VERSION,
      clientPublicKeyB64: toBase64(this.ephemeralKeyPair.publicKey),
      clientNonceB64: toBase64(this.clientNonce),
      capabilities: {
        framing: [2],
        payloadKinds: ['text', 'binary']
      },
      context: this.context
    };
  }

  getHelloJson(): string {
    return JSON.stringify(this.helloMessage);
  }

  isEstablished(): boolean {
    return this.sessionId !== null;
  }

  getTranscriptHash(): Uint8Array {
    if (!this.transcriptHash) {
      throw new Error('E2EE session not yet established');
    }
    return this.transcriptHash;
  }

  getTranscriptHashB64(): string {
    if (!this.transcriptHash) {
      throw new Error('E2EE session not yet established');
    }
    return this.transcriptHashB64;
  }

  processReady(ready: E2EEReadyMessage, pinnedDesktopPublicKeyB64: string): void {
    if (ready.type !== 'e2ee_ready' || ready.v !== E2EE_PROTOCOL_VERSION) {
      throw new Error('Unexpected e2ee_ready message type or version');
    }
    const pinnedBytes = fromBase64(pinnedDesktopPublicKeyB64);
    const desktopPubBytes = fromBase64(ready.desktopPublicKeyB64);
    if (desktopPubBytes.length !== 32 || !bytesEqual(desktopPubBytes, pinnedBytes)) {
      throw new Error('Desktop public key mismatch against pinned pairing offer');
    }
    if (ready.clientNonceB64 !== this.helloMessage.clientNonceB64) {
      throw new Error('Client nonce echo mismatch in e2ee_ready');
    }
    const desktopNonce = fromBase64(ready.desktopNonceB64);
    if (desktopNonce.length !== 32) {
      throw new Error('Invalid desktop nonce length');
    }
    if (
      !ready.selection ||
      ready.selection.framing !== 2 ||
      !Array.isArray(ready.selection.payloadKinds) ||
      ready.selection.payloadKinds.length !== 2 ||
      ready.selection.payloadKinds[0] !== 'text' ||
      ready.selection.payloadKinds[1] !== 'binary'
    ) {
      throw new Error('Unsupported e2ee_ready selection');
    }
    if (
      !ready.context ||
      ready.context.protocol !== this.context.protocol ||
      ready.context.initiator !== this.context.initiator ||
      ready.context.responder !== this.context.responder ||
      ready.context.transport !== this.context.transport ||
      (ready.context.relayHostId ?? '') !== (this.context.relayHostId ?? '')
    ) {
      throw new Error('Context mismatch in e2ee_ready');
    }

    const relayIdStr = this.context.relayHostId ?? '';
    const fields: Uint8Array[] = [
      encodeNamedField('domain', utf8Encode('orca-mobile-e2ee/v2/transcript')),
      encodeNamedField('mobile-to-desktop.type', utf8Encode('e2ee_hello')),
      encodeNamedField('mobile-to-desktop.version', uint32be(2)),
      encodeNamedField('mobile-to-desktop.client-public-key', this.ephemeralKeyPair.publicKey),
      encodeNamedField('mobile-to-desktop.client-nonce', this.clientNonce),
      encodeNamedField('mobile-to-desktop.capabilities.framing', encodeNumberList([2])),
      encodeNamedField('mobile-to-desktop.capabilities.payload-kinds', encodeStringList(['text', 'binary'])),
      encodeNamedField('mobile-to-desktop.context.protocol', utf8Encode(this.context.protocol)),
      encodeNamedField('mobile-to-desktop.context.initiator', utf8Encode(this.context.initiator)),
      encodeNamedField('mobile-to-desktop.context.responder', utf8Encode(this.context.responder)),
      encodeNamedField('mobile-to-desktop.context.transport', utf8Encode(this.context.transport)),
      encodeNamedField('mobile-to-desktop.context.relay-host-id', utf8Encode(relayIdStr)),
      encodeNamedField('desktop-to-mobile.type', utf8Encode('e2ee_ready')),
      encodeNamedField('desktop-to-mobile.version', uint32be(2)),
      encodeNamedField('desktop-to-mobile.desktop-public-key', desktopPubBytes),
      encodeNamedField('desktop-to-mobile.client-nonce-echo', this.clientNonce),
      encodeNamedField('desktop-to-mobile.desktop-nonce', desktopNonce),
      encodeNamedField('desktop-to-mobile.selection.framing', uint32be(2)),
      encodeNamedField('desktop-to-mobile.selection.payload-kinds', encodeStringList(['text', 'binary']))
    ];
    if (ready.selection.cipher !== undefined) {
      fields.push(encodeNamedField('desktop-to-mobile.selection.cipher', utf8Encode(ready.selection.cipher)));
    }
    fields.push(
      encodeNamedField('desktop-to-mobile.context.protocol', utf8Encode(ready.context.protocol)),
      encodeNamedField('desktop-to-mobile.context.initiator', utf8Encode(ready.context.initiator)),
      encodeNamedField('desktop-to-mobile.context.responder', utf8Encode(ready.context.responder)),
      encodeNamedField('desktop-to-mobile.context.transport', utf8Encode(ready.context.transport)),
      encodeNamedField('desktop-to-mobile.context.relay-host-id', utf8Encode(ready.context.relayHostId ?? ''))
    );

    const transcript = concatBytes(fields);
    const tHash = sha256(transcript);
    const salt = sha256(concatBytes([utf8Encode('orca-mobile-e2ee/v2/salt\0'), this.clientNonce, desktopNonce]));
    const info = concatBytes([utf8Encode('orca-mobile-e2ee/v2/session\0'), tHash]);
    const sharedSecret = nacl.box.before(desktopPubBytes, this.ephemeralKeyPair.secretKey);
    const expanded = hkdfSha256(sharedSecret, salt, info, 96);

    this.mobileToDesktopKey = new Uint8Array(expanded.subarray(0, 32));
    this.desktopToMobileKey = new Uint8Array(expanded.subarray(32, 64));
    this.sessionId = new Uint8Array(expanded.subarray(64, 96));
    this.transcriptHash = tHash;
    this.transcriptHashB64 = toBase64(tHash);
  }

  private buildHeader(directionByte: number, payloadKindByte: number, counter: bigint): Uint8Array {
    if (!this.sessionId) {
      throw new Error('E2EE session not established');
    }
    const header = new Uint8Array(42);
    header.set(this.sessionId, 0);
    header[32] = directionByte;
    header[33] = payloadKindByte;
    header.set(uint64be(counter), 34);
    return header;
  }

  private buildNonce(directionByte: number, payloadKindByte: number, counter: bigint): Uint8Array {
    if (!this.sessionId) {
      throw new Error('E2EE session not established');
    }
    const nonce = new Uint8Array(24);
    nonce.set(this.sessionId.subarray(0, 12), 0);
    nonce[12] = E2EE_PROTOCOL_VERSION;
    nonce[13] = directionByte;
    nonce[14] = payloadKindByte;
    nonce[15] = 0;
    nonce.set(uint64be(counter), 16);
    return nonce;
  }

  private sealBytes(payload: Uint8Array, payloadKindByte: number): Uint8Array {
    if (!this.mobileToDesktopKey) {
      throw new Error('E2EE session not established');
    }
    const counter = this.outboundCounter;
    this.outboundCounter += 1n;
    const header = this.buildHeader(0, payloadKindByte, counter);
    const nonce = this.buildNonce(0, payloadKindByte, counter);
    const plaintext = concatBytes([header, payload]);
    const boxed = nacl.secretbox(plaintext, nonce, this.mobileToDesktopKey);
    return concatBytes([nonce, boxed]);
  }

  private openBytes(frame: Uint8Array, payloadKindByte: number): Uint8Array {
    if (!this.desktopToMobileKey) {
      throw new Error('E2EE session not established');
    }
    if (frame.length < 24 + 16 + 42) {
      throw new Error('E2EE frame too short');
    }
    const counter = this.inboundCounter;
    const expectedNonce = this.buildNonce(1, payloadKindByte, counter);
    const frameNonce = frame.subarray(0, 24);
    if (!bytesEqual(frameNonce, expectedNonce)) {
      throw new Error('E2EE nonce mismatch');
    }
    const ciphertext = frame.subarray(24);
    const opened = nacl.secretbox.open(ciphertext, expectedNonce, this.desktopToMobileKey);
    if (!opened) {
      throw new Error('E2EE authentication tag verification failed');
    }
    const expectedHeader = this.buildHeader(1, payloadKindByte, counter);
    if (opened.length < 42 || !bytesEqual(opened.subarray(0, 42), expectedHeader)) {
      throw new Error('E2EE inner header mismatch');
    }
    this.inboundCounter += 1n;
    return opened.subarray(42);
  }

  sealText(text: string): string {
    const sealed = this.sealBytes(utf8Encode(text), 0);
    return toBase64(sealed);
  }

  sealBinary(payload: Uint8Array): Uint8Array {
    return this.sealBytes(payload, 1);
  }

  openText(frameB64: string): string {
    const raw = fromBase64(frameB64);
    const payload = this.openBytes(raw, 0);
    return utf8Decode(payload);
  }

  openBinary(frame: Uint8Array): Uint8Array {
    return this.openBytes(frame, 1);
  }
}
