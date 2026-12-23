# Meldingsvoorkeuren

Profielmenu > Instellingen > Meldingen slaat de hoofdschakelaar, categorieën en wedstrijdselectie per account op. De server filtert vóór het versturen; dit werkt ook als de app gesloten is. Favorieten gebruiken dezelfde sterren als Overzicht > Standen en worden in Supabase gesynchroniseerd. Instellingen overschrijven die favorieten niet.

Categorieën: nieuws, wedstrijdwijzigingen, trainingswijzigingen, clubagenda, evenementen, vergaderingen, wedstrijduitslagen en overige team-/accountmeldingen. Vergaderingen staan standaard uit. Nieuwe commissievergaderingen blijven stil, zoals eerder afgesproken. Wijzigingen van vergaderingen volgen de gekozen voorkeur.

## Activeren

1. Voer `supabase/notification_categories.sql` uit, na de bestaande `push_tokens_schema.sql`.
2. Zorg dat `supabase/push_dispatch_locks.sql` al is uitgevoerd. Voer daarna `supabase/match_notification_events.sql` uit voor blijvende anti-dubbelmeldingsregistratie.
3. Deploy `send-push-fcm` en `check-match-notifications` met de Supabase CLI. Bestaande Firebase-secrets blijven in gebruik.
4. Maak een willekeurig cron-secret aan. Stel dit in als `MATCH_NOTIFICATIONS_CRON_SECRET` bij de Edge Function-secrets en als `minerva_notifications_cron_secret` in Supabase Vault. Voeg daar ook `minerva_notifications_project_url` toe. Voer daarna `supabase/schedule_match_notifications.sql` uit. Gebruik hiervoor geen service-role sleutel.
5. Verspreid een nieuwe appbuild. Oudere clients blijven werken; hun bestaande meldingstitels worden door de server aan categorieën gekoppeld.

De wedstrijdcontrole draait elke vijf minuten, haalt de beschikbare Nevobo-programma's van alle geregistreerde competitieploegen op en vergelijkt wedstrijdtijd, sporthal en status. Alleen definitieve resultaten (`status.waarde = gespeeld`) leiden tot uitslagmeldingen. De eerste controle maakt uitsluitend een beginstand en verstuurt geen oude uitslagen. De bron is de officiële Nevobo API; bekendmaking hangt af van wanneer Nevobo de uitslag publiceert.

Elke unieke wedstrijdmelding wordt voor verzending atomair vastgelegd in `notification_match_events`. Dezelfde uitslag wordt daarna niet opnieuw aangeboden aan FCM, ook niet bij een gedeeltelijk mislukte verzending, een timeout of een fout bij het opslaan van de snapshot. Een gecorrigeerde score is een aparte melding. Bij een onzekere verzendstatus is niet opnieuw versturen een bewuste keuze: een nieuwe poging mag niet opnieuw alle succesvolle ontvangers bereiken. Aantallen verzonden meldingen en fouten blijven per event zichtbaar voor beheer.

Teamnamen worden uit de Nevobo-pouleindeling gelezen, inclusief het veld `omschrijving` en zo nodig de verwijzing naar het team. Zonder leesbare teamnamen wordt niet verstuurd; een poulecode of API-pad is geen geldige berichttekst.

Trainingswijzigingen blijven gericht aan de betrokken teamleden en ouders. Wedstrijdwijzigingen en uitslagen volgen de gekozen selectie alle teams/favorieten, ook voor teams waaraan de ontvanger niet als lid gekoppeld is. De hoofdschakelaar geldt voor alle categorieën. Als de server voorkeuren niet kan lezen, verstuurt hij geen ongefilterde push.

## Controle

- `flutter test test/notification_preferences_test.dart`
- `node --test supabase/functions/_shared/notification_preferences.test.ts`
- `node --test supabase/functions/_shared/match_notification_delivery.test.ts supabase/functions/_shared/nevobo_notification_data.test.ts`
- `npx deno check --config supabase/functions/deno.json supabase/functions/send-push-fcm/index.ts supabase/functions/check-match-notifications/index.ts`

SQL en functies moeten samen geactiveerd worden. De lokale bronwijzigingen activeren geen productiejob en versturen tijdens tests geen echte meldingen.

## Productiestatus (25 oktober 2026)

Geactiveerd op het gekoppelde project `fljannvmjspjphkssccz` (Minerva app):

- `notification_categories.sql` uitgevoerd; de bestaande dispatch-lockfunctie was aanwezig.
- `send-push-fcm` en `check-match-notifications` gedeployed.
- Apart cron-secret ingesteld in Edge Function-secrets en Supabase Vault; de cronjob gebruikt geen service-role sleutel als oproepsleutel.
- Stille beginmeting: HTTP 200, 161 wedstrijden gelezen, 127 recente/toekomstige snapshots opgeslagen, 0 verzonden meldingen, geen fouten.
- Cronjob `minerva-match-notifications` actief: iedere vijf minuten.
- Dezelfde oproep vanuit de database gecontroleerd: HTTP 200 met `skipped: true`, omdat de beginmeting minder dan 120 seconden geleden gestart was.
- Beide functies weigeren onbevoegde POST-oproepen met HTTP 401.

De automatische job is ingeschakeld; bij deze activering is nog geen periodieke run afgewacht en geen echte push naar een toestel verstuurd. De instellingenpagina vereist een appbuild met de nieuwe clientcode.

## Herstel herhaalde uitslagmeldingen (28 oktober 2026)

De oude controle sloeg de nieuwe snapshot pas op als alle pushverzendingen slaagden. Bij gedeeltelijke fouten bleef de uitslag daardoor nieuw en werden succesvolle ontvangers bij iedere controle opnieuw benaderd. Daarnaast ontbrak het Nevobo-veld `omschrijving` bij het lezen van teamnamen.

De job is voor herstel tijdelijk uitgeschakeld. De nieuwe controle gebruikt blijvende, uitsluitend voor de server toegankelijke claims per melding en verwerkt gedeeltelijke verzendfouten zonder de geobserveerde uitslag tegen te houden. De daadwerkelijke melding is zonder verzending geverifieerd als `Spirit DS 1 - Minerva DS 1 · 3–2`.

De bijgewerkte functie en SQL zijn op 28 oktober live gezet. De actuele uitslag is stil vastgelegd met een blijvende eventclaim. Daarna gaf zowel de proefcontrole als de normale servercontrole HTTP 200, 161 gecontroleerde wedstrijden, geen fouten en 0 verzonden meldingen; de proefcontrole had geen klaarstaande meldingen meer. De automatische vijfminutencontrole is vervolgens weer ingeschakeld. Vijftien servertests en de SQL-claimtest (met rollback) slagen.

Veilige beheermodi, alleen met het cron-secret:
- `{"dry_run":true}`: uitsluitend controleren en teksten tonen; geen push, eventclaims of snapshotwijzigingen.
- `{"baseline_only":true}`: de actuele beginstand en claims stil vastleggen; nooit FCM aanroepen. Gebruik dit tijdens herstel voordat de job weer actief wordt.

De serverfix vereist geen nieuwe appbuild. De store-uitrol staat los van dit herstel en wordt niet automatisch hervat.

## Afgeschermde toesteltest (28 oktober 2026)

Op expliciet verzoek getest met alleen `thijs@vvminerva.nl`, zonder broadcast en zonder wijziging van echte uitslagen of persoonlijke voorkeuren. Het account had twee iOS-tokenregistraties en geen Android-tokenregistratie.

- Testuitslag 3–2 met echte teamnamen: FCM accepteerde beide iOS-registraties; de gebruiker bevestigde correcte ontvangst op de iPhone.
- Na de echte verzending is een mislukte extra toestelverzending gesimuleerd. Drie herhalingen van dezelfde testuitslag werden alle geblokkeerd: 0 extra pushes.
- Scorecorrectie 2–3: door FCM geaccepteerd en door de gebruiker ontvangen. Ook drie herhalingen daarvan verstuurden 0 extra pushes.
- Testendpoint zonder authenticatie: HTTP 401. Ontvangers, broadcast en berichtinhoud kunnen niet door de testaanroep worden aangepast.
- Tijdelijke live functie `test-match-notifications` na afloop verwijderd en de ontvangerconfiguratie opgeruimd. De broncode en veiligheidstests blijven beschikbaar voor een gecontroleerde volgende test.

Android-ontvangst op een echt toestel is hiermee niet bevestigd; daarvoor moet een Android-toestel op het testaccount zijn aangemeld. Persoonlijke meldingsvoorkeuren zijn niet tijdelijk omgezet; de categorie- en favorietenfilters zijn afzonderlijk automatisch getest.
