# Paymos Ruby SDK

[English](README.md) | [简体中文](README.zh-CN.md) | [Русский](README.ru.md) | [Español](README.es.md) | **Deutsch** | [Türkçe](README.tr.md)

Offizieller Ruby-Client für die Paymos Merchant API — Rechnungen, Auszahlungen, Rückerstattungen, Salden sowie statische Kunden-Wallets mit ihrem Feed bestätigter Einzahlungen. Die einzige Laufzeitabhängigkeit ist Rubys offizielles `base64`-Gem (in modernen Ruby-Versionen separat erforderlich).

[![Video ansehen: Paymos-API-Schnellstart in 10 Minuten — von der Sandbox bis zu signierten Webhooks](https://i.ytimg.com/vi/aHQfHszuRBo/maxresdefault.jpg)](https://www.youtube.com/watch?v=aHQfHszuRBo)

> **Video-Walkthrough (1:22, Untertitel in 6 Sprachen):** [Auf YouTube ansehen](https://www.youtube.com/watch?v=aHQfHszuRBo)

```bash
gem install paymos
```

```ruby
require "paymos"

paymos = Paymos::Client.new(
  api_key: ENV.fetch("PAYMOS_API_KEY"),
  api_secret: ENV.fetch("PAYMOS_API_SECRET")
)

# Compatible amount-only call (products omitted or nil)
invoice = paymos.invoices.create(
  project_id: "prj_...",
  amount: "10.00",
  currency: "USD",
  external_order_id: "order_123"
)
paymos.invoices.each(status: [Paymos::InvoiceStatus::PAID]).each do |item|
  puts item.invoice_id
end
balances = paymos.balances.get
```

### Produktpositionen (`products[]`)

Übergeben Sie optional `products:` (`1..50` `Paymos::InvoiceProduct`-Instanzen oder Hashes), um Kaufdetails auf der gehosteten Checkout-Seite anzuzeigen, oder lassen Sie `products:` weg bzw. übergeben Sie `products: nil` für eine kompatible reine Betragsrechnung (`amount-only`). Jedes `Paymos::InvoiceProduct` benötigt `title:` (<= 200 Unicode-Skalarwerte), eine positive Ganzzahl `quantity:` und eine Dezimalzeichenkette `unit_amount:` (in der Rechnungswährung); `description:` (Klartext, <= 2000 Skalarwerte) ist ein optionales Schlüsselwortargument und wird bei `nil` nicht übertragen.

```ruby
# 1-item invoice with optional description
studio_pro = Paymos::InvoiceProduct.new(
  title: "Studio Pro",
  description: "One-month access",
  quantity: 2,
  unit_amount: "24.50"
)
single_invoice = paymos.invoices.create(
  project_id: "prj_...",
  amount: "47.00",
  currency: "USD",
  external_order_id: "order_product_single",
  products: [studio_pro]
)

# Multi-item cart including a minimal 3-field item (no description)
cart_invoice = paymos.invoices.create(
  project_id: "prj_...",
  amount: "59.00",
  currency: "USD",
  external_order_id: "order_product_multi",
  products: [
    studio_pro,
    Paymos::InvoiceProduct.new(title: "Priority Support", quantity: 1, unit_amount: "12.00")
  ]
)

(cart_invoice.order.products || []).each do |item|
  puts "#{item.title} x#{item.quantity} @ #{item.unit_amount}"
end
```

- **Maßgeblicher `amount`:** `amount` ist der exakte Gesamtbetrag der Bestellung und wird niemals aus `sum(quantity * unit_amount)` neu berechnet.
- **Replay des ersten Erfolgs:** Das erste erfolgreiche Erstellen friert `order.products` auf der Rechnung ein. Eine Wiederholung derselben `external_order_id` mit unverändertem `(amount, currency, network)` liefert HTTP 200 mit dem ursprünglichen `Paymos::Invoice` und `order.products`, selbst wenn `products` geändert wurde; eine Änderung von `(amount, currency, network)` wirft `Paymos::ConflictError` (`409 invoice_idempotency_conflict`). Ältere Rechnungen und `amount-only`-Rechnungen liefern `order.products == nil`.
- **Webhooks:** Signierte Rechnungs-Webhooks enthalten kein `products`-Feld.

Antworten sind unveränderliche Ruby-Objekte mit dokumentierten RBS-Signaturen (`sig/paymos.rbs`); Request-Schlüsselwörter bleiben im idiomatischen `snake_case` und entsprechen direkt dem Paymos-Wire-Contract.

### Katalog, Wechselkurse und Zahlungsmethoden

```ruby
# Öffentlicher Asset- und Netzwerkkatalog — GET /v1/catalog (ohne API-Key und HMAC-Header)
catalog = paymos.catalog.get

# Wechselkurse — GET /v1/rates (Payment-Key pk_ oder Payout-Key rk_)
rates = paymos.rates.get(currency: %w[USDT USDC], fiat: %w[USD EUR])

# Projekt-Zahlungsmethoden und payment_window_seconds — GET /v1/projects/{project_id}/payment-methods (pk_-Schlüssel)
methods = paymos.projects.payment_methods("prj_...")
puts "#{methods.payment_window_seconds}s, #{methods.items.length} methods"
```

### Auszahlungen, Gebührenschätzung und Idempotenz

Prüfen Sie mit einem Payout-Schlüssel (`rk_test_...` oder `rk_live_...`) verfügbare Netzwerke, Mindestbeträge, Gebühren und eine Warm/Cold-Schätzung vor der Auszahlung:

```ruby
options = paymos.withdrawals.options
estimate = paymos.withdrawals.estimate(
  currency: "USDT",
  network: "TRC20",
  destination_address: "TLa2f6VPqDgRE67v1736s7bJ8Ray5wYjU7",
  amount: "50.00"
)
puts "#{estimate.fee} (#{estimate.destination_state}) blockers=#{estimate.blockers}"

begin
  withdrawal = paymos.withdrawals.create(
    destination_address: "TLa2f6VPqDgRE67v1736s7bJ8Ray5wYjU7",
    network: "TRC20",
    currency: "USDT",
    amount: "50.00",
    external_order_id: "payout_2026_05_01_001",
    max_fee: "2.00" # optionale Gebührenobergrenze
  )
rescue Paymos::ConflictError => e
  if e.code == "withdrawal_fee_exceeded"
    puts "#{e.actual_fee} > #{e.max_fee}"
  elsif e.code == "withdrawal_idempotency_conflict"
    puts "#{e.existing_withdrawal_id}: #{e.conflicting_fields.join(', ')}"
  end
  raise
end

# Nach dem Broadcast enthalten Listeneinträge optional tx_hash und explorer_url
page = paymos.withdrawals.list(status: [Paymos::WithdrawalStatus::COMPLETED], limit: 20)
page.items.each { |item| puts "#{item.withdrawal_id} #{item.tx_hash} #{item.explorer_url}" }
```

Mit `max_fee:` lehnt der Server die Auszahlung per `409 withdrawal_fee_exceeded` (`e.actual_fee`, `e.max_fee`) ab, falls die aktuelle Gebühr darüber liegt. `withdrawals.create` prüft Parameter bei Wiederholungen strikt: dieselbe `external_order_id:` mit identischen Parametern liefert HTTP `200` samt `Idempotent-Replayed: true`, während abweichende Parameter `Paymos::ConflictError` (`409 withdrawal_idempotency_conflict`) mit `e.existing_withdrawal_id` und `e.conflicting_fields` (bei anderen Fehlern standardmäßig `[]`) auslösen.

Erstellen Sie Rechnungs-Rückerstattungen mit einem Payment-Schlüssel. Der Server berechnet den Betrag und liefert ihn als Dezimalzeichenkette zurück; Betrags- oder Zieladress-Argumente gibt es nicht:

```ruby
refund = paymos.refunds.create(
  invoice_id: invoice.invoice_id,
  mode: Paymos::RefundMode::OVERPAYMENT,
  external_order_id: "refund_order_123_overpayment"
)
puts "#{refund.withdrawal_id}: #{refund.amount} #{refund.currency}"

filters = {
  invoice_id: invoice.invoice_id,
  status: [Paymos::WithdrawalStatus::COMPLETED],
  created_from: "2026-01-01T00:00:00Z",
  created_to: "2027-01-01T00:00:00Z",
  limit: 100
}
page = paymos.refunds.list(**filters)
next_page = paymos.refunds.list(**filters, cursor: page.next_cursor) if page.next_cursor
refund = paymos.refunds.get(refund.withdrawal_id)
```

`full` erstattet die gesamte verbleibende Zahlung; `overpayment` erstattet den gesamten verbleibenden Überschuss. Bei einer Zahlung von 120 auf eine Rechnung über 100 ergeben sich zunächst 120 bzw. 20. Nachdem die Überzahlungs-Rückerstattung abgeschlossen ist, liefert eine neue volle Rückerstattung 100. Rückerstattungen und ihre Seiten sind unveränderlich, einschließlich ihrer Dezimalzeichenketten und des ersten Absenders.

Behalten Sie beim erneuten Versuch nach einem unklaren Ergebnis dieselbe Rechnung, denselben Modus und dieselbe `external_order_id` bei. Die Erstellung liefert 201 und ein identisches Replay liefert 200; beides ergibt ein `Paymos::Refund`. Ein Wechsel des Modus unter demselben Schlüssel wirft `Paymos::ConflictError` (409). Fehlende oder fremde Rückerstattungs-IDs werfen `Paymos::NotFoundError` (404). Zeiträume für Listen nutzen RFC-3339-Zeitstempel, und `paymos.refunds.each` bietet dieselbe begrenzte Cursor-Iteration wie bei Rechnungen. Rufen Sie in der Sandbox `paymos.refunds.simulate(refund.withdrawal_id, status: 'completed')` auf und lesen Sie die Rückerstattung anschließend erneut aus. Rückerstattungen haben eine eigene Liste und erscheinen nicht in der regulären Auszahlungsliste.

Ein Zahlungskanal ist ein wiederverwendbarer Satz von Einzahlungsadressen für genau einen Zahler. Erstellen Sie ihn, lesen Sie seine Netzwerke aus und rufen Sie anschließend regelmäßig den Feed bestätigter Einzahlungen ab, wobei Sie den Cursor speichern:

```ruby
channel = paymos.payment_channels.create(project_id: "prj_...", external_id: "customer_42")
channel.networks.each do |rail|
  next if rail.address.nil? # this rail has not provisioned yet

  puts "#{rail.network} #{rail.status} #{rail.address}"
end

feed = paymos.payment_channel_deposits.read(cursor: saved_cursor, limit: 100)
feed.items.each { |deposit| credit_deposit(deposit) } # one credit per deposit.id, see below
save_cursor(feed.next_cursor)
```

Vier Punkte, über die man stolpert, wenn man annimmt statt nachliest. Das Wiederholen derselben `external_id` liefert **denselben** Kanal zurück — Status `200` statt `201`, und beide Antworten enthalten einen Kanal; der Aufruf bei jedem Checkout ist also sicher: Eine Wiederholung erzeugt weder ein Duplikat noch einen Fehler. Die `address` eines Netzwerks bleibt `nil`, bis die Bereitstellung abgeschlossen ist, und ändert sich danach nie wieder — `nil` bedeutet „noch nicht bereit“, nicht „keine Adresse“. Ein `minimum_deposit` von `nil` bedeutet „derzeit kann kein Mindestbetrag angegeben werden“, niemals „kein Mindestbetrag“ — wer es als Null interpretiert, akzeptiert Einzahlungen unterhalb des aktuellen Minimums, die nie gutgeschrieben werden. Und `next_cursor` ist niemals leer, nicht einmal auf einer Seite ohne Einträge: Speichern Sie ihn und setzen Sie beim nächsten Abruf dort fort, statt bis `nil` zu iterieren wie bei `each` für Listen. Eine solche Schleife läuft entweder endlos weiter oder bricht auf der ersten ruhigen Seite ab und lässt den Abgleich unbemerkt zurückfallen. `confirmed_from` legt nur die Untergrenze für den allerersten Abruf fest; danach übernimmt der gespeicherte Cursor die Fortsetzung.

API-Fehler werfen typisierte Unterklassen von `Paymos::ApiError` und bewahren Status, Problemfelder, Header, Response-Body sowie `Retry-After`. Cursor-Helfer arbeiten verzögert (lazy), sind begrenzt und lehnen wiederholte Cursor ab.

Geben Sie das API-Secret niemals in einem Browser oder einer mobilen Anwendung preis. Prüfen Sie Webhook-Signaturen noch vor dem JSON-Parsing anhand des exakten rohen Request-Bodys.

```ruby
event = Paymos::WebhookVerifier.new(ENV.fetch("PAYMOS_WEBHOOK_SECRET"))
  .construct_event(request.env.fetch("HTTP_X_WEBHOOK_SIGNATURE"), request.body.read)
```

Jedes `payment_channel.deposit.*`-Event trägt eine vollständige Zahlungskanal-Einzahlung als `data`; `data` kommt als normaler `Hash` zurück, daher übergeben Sie ihn an `PaymentChannelDeposit.from`, um dasselbe typisierte Modell wie aus dem Einzahlungs-Feed zu erhalten:

```ruby
case event.event_type
when "payment_channel.deposit.confirmed"
  deposit = Paymos::PaymentChannelDeposit.from(event.data)
  credit_deposit(deposit) if deposit.is_final # once per deposit.id, shared with the feed
end
```

Sowohl der Feed als auch der Einzahlungs-Webhook melden dieselben Einzahlungen; daher laufen beide über eine einzige `credit_deposit`-Methode, die über die eigene `id` der Einzahlung (`pcd_...`) dedupliziert wird. Eine Skizze mit dem `pg`-Gem (`credited_deposits.deposit_id` als Primärschlüssel):

```ruby
def credit_deposit(deposit)
  return unless deposit.is_final && deposit.project_id == MY_PROJECT_ID && deposit.is_test == MY_IS_TEST

  db.transaction do |tx|
    # The insert and the balance update commit together or not at all. A second
    # delivery, a second endpoint's copy, or a re-read feed page inserts nothing.
    inserted = tx.exec_params(
      'INSERT INTO credited_deposits (deposit_id, payer, amount) VALUES ($1, $2, $3::numeric) '       'ON CONFLICT (deposit_id) DO NOTHING',
      [deposit.id, deposit.payment_channel_external_id, deposit.net]
    )
    if inserted.cmd_tuples == 1
      tx.exec_params('UPDATE balances SET amount = amount + $1::numeric WHERE payer = $2',
                     [deposit.net, deposit.payment_channel_external_id])
    end
  end
end
```

`event.event_id` identifiziert eine einzelne Zustellung, keine Zahlung. Paymos erzeugt für jeden abonnierten Webhook-Endpunkt ein eigenes Event mit eigener `event_id`, und jedes spätere Event zu derselben Rechnung oder Einzahlung erhält ebenfalls eine eigene `event_id`. Speichern Sie `event_id`, um erneut zugestellte Requests zu überspringen, verknüpfen Sie Guthaben und Auftragsabwicklung jedoch an die fachliche Identität: die Rechnung/Bestellung bei Rechnungs-Events und die Einzahlungs-`id` bei Einzahlungs-Events. Schreiben Sie diesen Schlüssel in derselben Datenbanktransaktion wie die Bestell- oder Saldenänderung.

`confirming` und `reorged` sind rein hinweisend und können außerhalb der Reihenfolge eintreffen — ein `confirming` kann nach dem `confirmed` derselben Einzahlung ankommen, und ein `reorged` kann durch ein späteres `confirmed` abgelöst werden. Schreiben Sie Beträge ausschließlich bei `payment_channel.deposit.confirmed` mit `is_final == true` gut und lassen Sie niemals zu, dass ein hinweisendes Event eine bereits als bestätigt bekannte Einzahlung zurücksetzt: Eine Gutschrift schon bei `confirming` gibt Waren für Mittel frei, die ein Reorg noch zurückrollen kann.

Unterstützt wird Ruby 3.1 oder neuer. Siehe `conformance/contract.json` für den sprachübergreifenden Protokollvertrag und https://paymos.io/de/docs/server-sdks für den vollständigen API-Leitfaden.

## 401 und 403 sind unterschiedliche Probleme

Ein **401** bedeutet, dass die Zugangsdaten fehlen, fehlerhaft formatiert sind oder nicht verifiziert werden können — korrigieren Sie den Schlüssel oder die Systemuhr für die Signierung und brechen Sie weitere Wiederholungen ab.

Ein **403** bedeutet, dass der Schlüssel akzeptiert wurde, aber etwas anderes die Anfrage abgelehnt hat. Dahinter verbergen sich zwei völlig verschiedene Situationen:

- **falscher Schlüsseltyp für diesen Aufruf** — `payout_key_required`, `payment_key_required`, `forbidden`;
- **der Schlüssel stimmt, aber der Konto- oder Projektstatus lehnt ab** — `whitelist_required`, `merchant_suspended`, `widget_inactive`, `terminal_not_enabled`, `not_sandbox`.

Wenn ein Kunde eine Auszahlungsadresse eingibt, die noch nicht auf der Whitelist steht, liegt der zweite Fall vor: Mit Ihren Zugangsdaten ist alles in Ordnung, und deswegen den Bereitschaftsdienst zu alarmieren wäre der falsche Schritt. Werten Sie immer zuerst den Fehler-`code` aus, bevor Sie Maßnahmen einleiten.

`Paymos::PermissionError` ist eine Unterklasse von `Paymos::AuthenticationError`, sodass ein vor dieser Aufteilung geschriebener `rescue`-Block weiterhin 403 abfängt.
