# UniFi WAN Rescue – brukerveiledning for support

Bruk programmet når internettleverandøren har gitt kunden en **ny fast offentlig IP-adresse**,
og UniFi-gatewayen (UXG) har gått offline på grunn av det. Programmet setter den nye IP-en på
gatewayen uten fabrikkreset, så den kommer på nett igjen.

Du trenger ikke kunne UniFi. Programmet sjekker det du skriver inn, endrer ingenting før du
bekrefter, og en omstart av gatewayen angrer alt.

## Før du drar ut

- [ ] **Programmet** på PC-en: last ned nyeste versjon under **Releases** i repoet
      (`UniFi-WAN-Rescue.exe` for Windows, `UniFi-WAN-Rescue-macOS.zip` for Mac).
      Gjør det på forhånd – det er ikke internett på stedet.
- [ ] **Innlogging til gatewayen**: brukernavn (vanligvis `root`) og passord. Spør UniFi-ansvarlig
      etter «device SSH»-innloggingen.
- [ ] **Fra leverandøren**: ny IP-adresse, nettmaske (f.eks. `255.255.255.248`) og gateway.
- [ ] **Nettverkskabel**.
- [ ] **Avtal med UniFi-ansvarlig** at de legger inn den samme nye IP-en i UniFi-kontrolleren
      (se steg 1). Det kan gjøres fra et annet sted.

Første gang programmet åpnes på en maskin, kommer en advarsel fordi det ikke er signert:
- **Windows:** «Windows protected your PC» → *More info* → *Run anyway*.
- **Mac:** se «First launch warnings» i [README](../README.md#first-launch-warnings-unsigned-app).

**Mac:** Spør macOS om programmet får finne enheter på det lokale nettverket, velg **Tillat**.
Ellers får programmet ikke kontakt med gatewayen.

## Slik gjør du det

1. **Få den nye IP-en lagt inn i UniFi-kontrolleren først.** UniFi-ansvarlig legger inn ny IP,
   maske og gateway på gatewayens internett-innstillinger (WAN). Den blir stående som ventende.
   Hoppes dette over, kan kontrolleren sette tilbake den gamle IP-en senere.
2. **Koble PC-en til gatewayen med kabel.** Bruk en LAN-port eller en switch bak gatewayen –
   ikke internettporten.
3. **Åpne programmet.** Gateway-adressen er fylt inn. Skriv brukernavn og passord og trykk
   **Connect**.
4. **Sjekk internettporten.** Den nåværende er merket med «← current internet port».
   - Står feltet tomt, fant ikke programmet porten. Velg internettporten selv.
   - Porter merket «(LAN – can't be used)» er der PC-en er koblet til, og kan ikke velges.
5. **Fyll inn ny IP, nettmaske og gateway** fra leverandøren. Masken kan skrives som
   `255.255.255.248` eller `29`.
6. **Trykk «Test only (no changes)».** Programmet viser hva det ville gjort, uten å endre noe.
7. **Trykk «Change IP»** og bekreft. Det tar vanligvis under ett minutt, av og til opptil to.
   - Har porten flere offentlige IP-er, byttes bare den første. Programmet sier fra. Gi beskjed
     til UniFi-ansvarlig.
8. **Les resultatet.** Grønt banner og «Done!» betyr at gatewayen er på nett igjen. Den skal
   vises som online i UniFi innen 1–2 minutter. Gi beskjed til UniFi-ansvarlig.
   Gult banner betyr at den nye IP-en virker, men ikke navneoppslag (DNS). Ikke angre.
9. **Ikke start gatewayen på nytt** før UniFi-ansvarlig bekrefter at kontrolleren har sendt
   den nye innstillingen. En omstart før det gir den gamle IP-en tilbake.

## Hvis noe går galt

**Angre alt:** start gatewayen på nytt (trekk strømmen i 10 sekunder). Den kommer opp med de
gamle innstillingene.

| Melding | Hva du gjør |
| --- | --- |
| «Couldn't reach the gateway» | Sjekk kabelen og at PC-en står i en LAN-port. Sjekk gateway-adressen. På Mac: åpne Systeminnstillinger → Personvern og sikkerhet → Lokalt nettverk, slå på UniFi WAN Rescue, og åpne programmet på nytt. |
| «Login failed» | Feil brukernavn eller passord. Spør UniFi-ansvarlig etter device SSH-innloggingen. |
| «This user can't make changes» | Brukeren er ikke root og har ikke sudo. Logg inn som `root`. |
| «… gets its IP automatically (DHCP)» | Porten bruker DHCP og trenger ikke ny fast IP. Overgang til fast IP gjøres i UniFi-kontrolleren. |
| «… uses PPPoE» | Programmet endrer bare fast IP. Bytte av tilkoblingstype gjøres i UniFi-kontrolleren. |
| «… is part of br0» / «this SSH connection runs over …» | Du har valgt LAN-porten. Velg internettporten. |
| «Provider gateway does not answer ping» (gult) | Bare en advarsel – noen leverandører svarer ikke på ping. Se om «Internet works» er grønn. |
| «No internet through …» (rødt) | Sjekk IP, maske og gateway mot det leverandøren ga. Sjekk at internettkabelen sitter i riktig port og at leverandørens boks er på. |
| «The new IP works, but name lookup (DNS) does not» (gult) | Ikke angre. Vent noen minutter. Er gatewayen fortsatt offline i UniFi, be UniFi-ansvarlig sjekke DNS-serverne for denne WAN-en. |
| «… not in the same network as …» | IP, maske og gateway passer ikke sammen. Sjekk dem mot det leverandøren ga. |
| «This port has more than one public IP» (gult) | Bare den første IP-en byttes. Gi beskjed til UniFi-ansvarlig. |
| «The new IP is gone …» | Gatewayen satte tilbake de gamle innstillingene. Kontakt UniFi-ansvarlig. |
| «Controller not confirmed yet» (gult) | Internett virker, men kontrolleren har ikke svart ennå. Be UniFi-ansvarlig sjekke om noen minutter, og at kontrolleren tillater den nye IP-en. |

Detaljer for feilsøking lagres på gatewayen i en loggfil; navnet vises nederst i programmet.

## Oppdatere programmet

Programmet oppdaterer seg ikke selv. Versjonen står i tittellinjen (f.eks. *UniFi WAN Rescue v1.5*).
Last ned nyeste versjon under **Releases** og bytt ut den gamle. Fremgangsmåte for Mac og
Windows: se «Updating to a new version» i [README](../README.md#updating-to-a-new-version).
