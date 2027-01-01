#!/usr/bin/env node
// Prints Ouro MD's newest uploads for the Mac as App Store Connect lists them, or fails. It only reads.
// Uploads and not builds: a build is only listed once Apple has processed it, which can take a day.
//   node scripts/app-store-uploads.mjs      with ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_BASE64 set
import { sign } from "node:crypto";

const { ASC_KEY_ID: kid, ASC_ISSUER_ID: iss, ASC_KEY_BASE64: key } = process.env;
try {
  if (!kid || !iss || !key) throw new Error("the App Store Connect API key isn't set");
  const part = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const now = Math.floor(Date.now() / 1000);
  const claim = `${part({ alg: "ES256", kid, typ: "JWT" })}.${part({ iss, iat: now, exp: now + 300, aud: "appstoreconnect-v1" })}`;
  const signature = sign("sha256", Buffer.from(claim), { key: Buffer.from(key, "base64").toString(), dsaEncoding: "ieee-p1363" });
  const url = new URL("https://api.appstoreconnect.apple.com/v1/apps/6787262892/buildUploads");
  for (const [name, value] of Object.entries({ "filter[platform]": "MAC_OS", "fields[buildUploads]": "cfBundleVersion,state,uploadedDate", sort: "-uploadedDate", limit: "200" })) {
    url.searchParams.set(name, value);
  }
  const response = await fetch(url, { headers: { Authorization: `Bearer ${claim}.${signature.toString("base64url")}` }, signal: AbortSignal.timeout(30_000) });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  console.log(await response.text());
} catch (error) {
  console.error(`App Store Connect wasn't read: ${error.message}`);
  process.exitCode = 1;
}
