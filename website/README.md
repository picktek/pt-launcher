# PT Launcher public pages

Static HTML/CSS, no JavaScript, analytics or tracking cookies. Brand assets match the approved app design. Contact: luka@picktek.com.

Target: https://pt-launcher.ldev.cloud on the existing Cloudflare account. The worker config declares its custom domain.

From the repo root:

```sh
npx --yes wrangler@4.136.0 deploy --config website/wrangler.jsonc
```

Only `website/public` is published. `review/pt-launcher-samples.zip` contains fictional data without tokens or real account information. Keep its URL stable for future Apple reviews.
