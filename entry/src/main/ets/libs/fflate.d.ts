export interface GunzipOptions {
  out?: Uint8Array;
}

export declare function gunzipSync(data: Uint8Array, opts?: GunzipOptions): Uint8Array;
export declare function gzipSync(data: Uint8Array): Uint8Array;
