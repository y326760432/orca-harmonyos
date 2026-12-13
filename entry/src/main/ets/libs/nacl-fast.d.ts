export interface BoxKeyPair {
  publicKey: Uint8Array;
  secretKey: Uint8Array;
}

export interface SignKeyPair {
  publicKey: Uint8Array;
  secretKey: Uint8Array;
}

export interface NaclBox {
  keyPair(): BoxKeyPair;
  before(publicKey: Uint8Array, secretKey: Uint8Array): Uint8Array;
  readonly publicKeyLength: number;
  readonly secretKeyLength: number;
  readonly sharedKeyLength: number;
}

export interface NaclSecretbox {
  (msg: Uint8Array, nonce: Uint8Array, key: Uint8Array): Uint8Array;
  open(box: Uint8Array, nonce: Uint8Array, key: Uint8Array): Uint8Array | null;
  readonly keyLength: number;
  readonly nonceLength: number;
  readonly overheadLength: number;
}

export interface NaclSignKeyPairFn {
  (): SignKeyPair;
  fromSeed(seed: Uint8Array): SignKeyPair;
}

export interface NaclSignDetachedFn {
  (msg: Uint8Array, secretKey: Uint8Array): Uint8Array;
  verify(msg: Uint8Array, signature: Uint8Array, publicKey: Uint8Array): boolean;
}

export interface NaclSign {
  keyPair: NaclSignKeyPairFn;
  detached: NaclSignDetachedFn;
  readonly publicKeyLength: number;
  readonly secretKeyLength: number;
  readonly seedLength: number;
  readonly signatureLength: number;
}

export interface NaclModule {
  box: NaclBox;
  secretbox: NaclSecretbox;
  sign: NaclSign;
  randomBytes(n: number): Uint8Array;
  setPRNG(fn: (x: Uint8Array, n: number) => void): void;
  verify(x: Uint8Array, y: Uint8Array): boolean;
}

declare const nacl: NaclModule;
export default nacl;
