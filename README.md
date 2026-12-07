# PretixMonkey

Einfaches Skript, um alle Rechnungsdaten einer Veranstaltung aus der Pretix-API zu exportieren.

# Voraussetzungen

* Elixir 1.20 und Erlang/OTP 29 müssen installiert sein (die genauen Versionen stehen in `mise.toml`).
* Es wird eine Pretix-Organisation und eine Veranstaltung benötigt, auf die der API-Token zugreifen kann.
* Es wird ein API-Token für die Organisation benötigt, welches die Berechtigung für die Veranstaltung besitzt.
* Es wird ein Verrechnungskonto benötigt, welches die Rechnungen verbuchen kann.

# Installation

Das Programm ist als Mix-Escript installierbar:

```
mix escript.build
```

# Verwendung

Zum Start des Programms müssen diese Optionen oder Umgebungsvariablen gesetzt werden:

* PRETIX_ORGANIZER oder --organizer
* PRETIX_EVENT oder --event
* PRETIX_TOKEN oder --token

Für alle anderen Optionen können Standardwerte verwendet werden. In der Regel sollte ein Verrechnungskonto und ein Kontenrahmen gesetzt werden. Wenn kein anderer Kontenrahmen gesetzt wird, wird "SKR04" verwendet.

```

  Usage:
    pretix_monkey [options]

  Options:
    -o, --output            Output file path (defaults to stdout)
    -O, --organizer         Pretix organizer slug (or PRETIX_ORGANIZER env var)
    -E, --event            Pretix event slug (or PRETIX_EVENT env var)
    -T, --token            Pretix API token (or PRETIX_TOKEN env var)
    -1, --ks1              Kostenstelle1 (optional)
    -2, --ks2              Kostenstelle2 (optional)
    -B, --belegnr          BelegNr prefix (defaults to "Pretix")
    -V, --verrechnungskonto Account number (defaults to "9000")
    -K, --kontenrahmen     Chart of accounts, "skr03" or "skr04" (defaults to "skr04")
    -S, --source           "invoices", "orders" or "auto" (defaults to "auto": invoices,
                           or paid orders if the event has no invoices)
    -C, --storno-steuer    Tax rate (e.g. "7") for cancellation fees that have no tax in
                           Pretix; only applies when exporting orders (default: keep as is)

  Environment:
    PRETIX_ORGANIZER      Alternative to --organizer
    PRETIX_EVENT         Alternative to --event
    PRETIX_TOKEN         Alternative to --token
```


# Rechnungen oder Bestellungen

Standardmäßig werden die Rechnungen der Veranstaltung exportiert. Hat eine Veranstaltung keine Rechnungen (weil die Rechnungserzeugung in Pretix abgeschaltet ist), werden stattdessen automatisch die bezahlten Bestellungen gebucht: eine Zeile pro Position und Gebühr, Belegnummer ist der Bestellcode (z.B. `Pretix-PCBDW`), Datum ist das Zahlungsdatum. Stornierte Positionen, Bestellungen im Testmodus und Positionen mit 0 € werden übersprungen. Mit `--source invoices` oder `--source orders` lässt sich die Quelle fest vorgeben.

Stornogebühren, die in Pretix ohne Steuer angelegt wurden (Einstellung „keine Steuer“ für Stornogebühren), bleiben im Export ohne Steuersatz und Gegenkonto. Mit `--storno-steuer 7` (oder `19`) werden sie beim Export aus Bestellungen stattdessen mit diesem Satz gebucht; das Programm meldet jede solche Gebühr auf der Konsole.

# Ergebnis

Das Ergebnis ist eine CSV-Datei, welche die Rechnungsdaten enthält. Diese können dann in die Buchhaltung importiert werden. Die derzeitige Struktur der CSV-Datei ist für den Import in der Buchhaltung von "MonKey Office" vorgesehen, kann aber je nach Bedarf angepasst werden.

