# timetables-dwh

DWH-Seite des timetables-Projekts (PoC): Sternschema, ETL-Prozedur, Datamart und
ML-Artefakte auf einer eigenen PostgreSQL-Instanz, angebunden an die OLTP-Datenbank
der Spring-Boot-App ([timetables](https://github.com/heinerbilch/timetables)) per
`postgres_fdw`.

## Aufbau

```
ddl/          Sternschema (dim_*, fact_fahrt), FDW-Server, Rollen – siehe fdw2.sql / oltp_readonly.sql
ddl/dwh_tt.sql  pg_dump des DWH (Referenz)
procs/        etl_lauf.sql – idempotente ETL-Prozedur (Fenster-DELETE + Fact-Upsert, DQ-Gates, Protokoll)
datamart/     dm_puenktlichkeit.sql – Auswertungs-Datamart
ml/           fact_prognose.sql – ML-Features/Tabelle für Verspätungsprognose
monitoring/   Monitoring/Alerting für ETL-Läufe (ab WBS 4.2)
```

## Setup-Reihenfolge

1. `ddl/dwh.sql` / `ddl/dwh_timetables.sql` – DWH-Schema anlegen
2. `ddl/oltp_readonly.sql` auf der **OLTP-Instanz** ausführen (Rolle + Leserechte)
3. `ddl/fdw2.sql` auf der **DWH-Instanz** ausführen (FDW-Server + User Mapping + Import)
4. `procs/etl_lauf.sql` anlegen, dann Lauf: `CALL dwh.etl_lauf(<fenster_start>, <fenster_ende>);`

## IDE-Workspace (Theia / VS Code)

Workspace-Root ist dieses Repo. Extensions (Open VSX): **SQLTools** +
**SQLTools PostgreSQL Driver**. DB-Connections lokal anlegen:

```
cp .vscode/settings.json.example .vscode/settings.json   # .vscode/ ist gitignored
```

Platzhalter (`<oltp-host>`) ersetzen; Passwörter trägt SQLTools aus `~/.pgpass`,
nicht aus der settings.json. Zwei Connections: `dwh-lokal` (localhost, DB
`dwh_timetables`) und `oltp-readonly` (nur lesend, FDW-Ziel). Ad-hoc-Queries und
EXPLAIN-Outputs gehören nach `scratch/` (ebenfalls gitignored).

## Sicherheit

Dieses Repo ist für Publikation vorgesehen und wurde sanitized: Passwörter und der
OLTP-Host sind Platzhalter (`<oltp_readonly_password>`, `<oltp-host>`). Echte Werte
gehören nicht ins Repo, sondern lokal in Umgebungsvariablen bzw. `~/.pgpass`.
