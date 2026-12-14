# Accounts and costs (advice only, nothing has been bought)

All prices are approximate and were NOT checked live. **VERIFY each on the official pricing page
before signing up.**

| Account | Needed by | Approx. cost | Notes |
|---|---|---|---|
| GitHub (private repo) | Phase 0 | Free plan includes private repos and a monthly Actions minutes quota | macOS/Windows runners use minutes faster than Linux. VERIFY: GitHub pricing + Actions billing |
| VPS (Hetzner cheapest / DigitalOcean easiest) | When deploying the Hub | ~€4–8/mo Hetzner, ~$6–12/mo DigitalOcean, 2 vCPU / 2–4 GB | VERIFY: provider pricing |
| Domain + Cloudflare DNS | With VPS | Domain ~KES 1,000–2,000/yr; Cloudflare DNS free plan | VERIFY: registrar/KENIC |
| Uptime monitor | With VPS | Free tiers exist (e.g. UptimeRobot) | Monitor `https://<HUB_DOMAIN>/healthz` |
| Safaricom Daraja | Phase 2 | Portal free; normal M-Pesa tariffs apply; Go-Live per shop | VERIFY: Daraja docs |
| KRA eTIMS (VSCU) | Phase 3 | KRA software free; certification takes time/paperwork | **Legal:** sandbox testing, bio-data form, approval before production. VERIFY: KRA eTIMS VSCU spec |
| Google Play Console | First Android release | $25 one-time | First release uploaded by hand |
| Telegram bot | Phase 5 | Free | |
| Apple Developer | iOS / macOS notarization | $99/yr | Later |
| Windows code signing | Optional | Azure Trusted Signing ~$10/mo or OV cert ~$200–400/yr | Without it SmartScreen warns |

## Legal reminders
- **Kenya Data Protection Act 2019**: customer phones and chats are personal data; you may need ODPC
  registration. Get professional advice.
- **KRA**: no production invoices until certified.
- **Messaging**: marketing messages need opt-in consent.
