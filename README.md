# n8n Desktop

Natives macOS-Wrapper für n8n — startet n8n lokal und zeigt die Oberfläche in einer Fullscreen-WebView an.

## Voraussetzungen

- macOS 13+
- Node.js & npm
- n8n global installiert:

```bash
npm install -g n8n
```

## Bauen & Starten

Projekt in Xcode öffnen:

```bash
open N8NDesktop.xcodeproj
```

Dann ⌘R zum Starten.

## Features

- Startet n8n automatisch beim App-Start auf Port 5678
- Läuft im Hintergrund (Menüleisten-Icon) wenn das Fenster geschlossen wird
- **n8n aktualisieren** via Menüleiste oder ⌘⇧U
- **n8n neu starten** via ⌘⇧R
- Fehleranzeige mit Hinweisen falls n8n nicht installiert ist
- Fenster per Klick auf Menüleisten-Icon wieder öffnen

## Architektur

| Datei | Aufgabe |
|---|---|
| `N8NDesktopApp.swift` | SwiftUI App-Einstiegspunkt, Menüs |
| `AppDelegate.swift` | Status-Bar-Icon, Hintergrundmodus |
| `N8NManager.swift` | n8n-Prozess starten/stoppen/aktualisieren |
| `ContentView.swift` | WKWebView + Lade- und Fehleransichten |
