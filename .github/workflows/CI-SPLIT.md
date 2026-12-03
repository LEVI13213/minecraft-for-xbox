# CI: Push prüft, Dispatch baut

Push auf jeden Branch fährt `rust-check` + `shell` (Rust-/C++-Fehler in ~10 min). Der schwere
`msix`-Job läuft nur noch bei `workflow_dispatch` und `v*`-Tags:

```yaml
  msix:
    needs: [rust-check, shell]
    if: github.event_name == 'workflow_dispatch' || startsWith(github.ref, 'refs/tags/v')
```

Damit kann ein Nachfolge-Push den laufenden Spielbar-Build nicht mehr abbrechen (bisher: jeder
Push cancelt den ganzen Run, auch einen 20-minütigen 460-MB-Upload).

Spielbaren Build anstoßen: `gh workflow run build.yml -f version=X.Y.Z.0 -f embed_resources=true`.
Alternativ (sauberer, wenn Builds lange laufen): die Concurrency-Gruppe nur für Nicht-Dispatch-Runs
wechseln lassen, z. B._main.yml `github.event_name == 'workflow_dispatch' && github.run_id || github.ref``
als `group:` — dann laufen Dispatch-Builds nie parallel gegeneinander und werden nie abgebrochen.

