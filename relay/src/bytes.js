export const toBase64URL = (bytes) => btoa(Array.from(new Uint8Array(bytes), (byte) => String.fromCharCode(byte)).join("")).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
export const fromBase64URL = (text) => Uint8Array.from(atob(text.replaceAll("-", "+").replaceAll("_", "/")), (letter) => letter.charCodeAt(0));
export const sha256 = async (text) => toBase64URL(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
