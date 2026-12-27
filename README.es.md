# SDK de Paymos para Ruby

[English](README.md) | [简体中文](README.zh-CN.md) | [Русский](README.ru.md) | **Español** | [Deutsch](README.de.md) | [Türkçe](README.tr.md)

Cliente oficial de Ruby para la Paymos Merchant API: facturas, retiros, reembolsos, saldos y carteras estáticas por cliente con su flujo de depósitos confirmados. Su única dependencia en tiempo de ejecución es la gema oficial `base64` de Ruby (requerida por separado en versiones modernas de Ruby).

[![Ver vídeo: inicio rápido de la API de Paymos en 10 minutos — del entorno sandbox a webhooks firmados](https://i.ytimg.com/vi/aHQfHszuRBo/maxresdefault.jpg)](https://www.youtube.com/watch?v=aHQfHszuRBo)

> **Recorrido en vídeo (1:22, subtítulos en 6 idiomas):** [Ver en YouTube](https://www.youtube.com/watch?v=aHQfHszuRBo)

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

### Líneas de producto (`products[]`)

Pasa el argumento opcional `products:` (`1..50` instancias de `Paymos::InvoiceProduct` o `Hash`) para mostrar el contexto de la compra en el checkout alojado, u omite `products:` / pasa `products: nil` para una factura compatible solo con importe (`amount-only`). Cada `Paymos::InvoiceProduct` requiere `title:` (<= 200 valores escalares Unicode), entero positivo `quantity:` y cadena decimal `unit_amount:` (en la divisa de la factura); `description:` (texto plano, <= 2000 valores escalares) es un argumento con nombre opcional que se omite en la transmisión cuando es `nil`.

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

- **`amount` autoritativo:** `amount` es el total exacto del pedido y nunca se recalcula a partir de `sum(quantity * unit_amount)`.
- **Repetición del primer éxito:** la primera creación exitosa congela `order.products` en la factura. Repetir el mismo `external_order_id` con `(amount, currency, network)` sin cambios devuelve HTTP 200 con el `Paymos::Invoice` y `order.products` originales, incluso si `products` ha cambiado; modificar `(amount, currency, network)` lanza `Paymos::ConflictError` (`409 invoice_idempotency_conflict`). Las facturas heredadas y `amount-only` devuelven `order.products == nil`.
- **Webhooks:** los webhooks de factura firmados omiten `products`.

Las respuestas son objetos Ruby inmutables con firmas RBS documentadas (`sig/paymos.rbs`); los argumentos con nombre mantienen el formato idiomático `snake_case` y se traducen directamente al contrato de red de Paymos.

### Catálogo, tipos de cambio y métodos de pago

```ruby
# Catálogo público de activos y redes — GET /v1/catalog (sin clave API ni cabeceras HMAC)
catalog = paymos.catalog.get

# Tipos de cambio — GET /v1/rates (clave Payment pk_ o Payout rk_)
rates = paymos.rates.get(currency: %w[USDT USDC], fiat: %w[USD EUR])

# Métodos de pago del proyecto y payment_window_seconds — GET /v1/projects/{project_id}/payment-methods (clave pk_)
methods = paymos.projects.payment_methods("prj_...")
puts "#{methods.payment_window_seconds}s, #{methods.items.length} methods"
```

### Retiros, estimación de comisión e idempotencia

Usa una clave Payout (`rk_test_...` o `rk_live_...`) para consultar redes disponibles, mínimos, comisiones y la estimación `warm`/`cold` antes de crear un retiro:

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
    max_fee: "2.00" # límite máximo de comisión opcional
  )
rescue Paymos::ConflictError => e
  if e.code == "withdrawal_fee_exceeded"
    puts "#{e.actual_fee} > #{e.max_fee}"
  elsif e.code == "withdrawal_idempotency_conflict"
    puts "#{e.existing_withdrawal_id}: #{e.conflicting_fields.join(', ')}"
  end
  raise
end

# Los elementos de withdrawals.list incluyen tx_hash y explorer_url opcionales al difundirse
page = paymos.withdrawals.list(status: [Paymos::WithdrawalStatus::COMPLETED], limit: 20)
page.items.each { |item| puts "#{item.withdrawal_id} #{item.tx_hash} #{item.explorer_url}" }
```

Pasar `max_fee:` rechaza el retiro con `409 withdrawal_fee_exceeded` (`e.actual_fee`, `e.max_fee`) si la comisión real supera ese tope. `withdrawals.create` valida estrictamente los parámetros al reintentar: repetir el mismo `external_order_id:` con parámetros idénticos devuelve HTTP `200` con `Idempotent-Replayed: true`, mientras que cambiar parámetros lanza `Paymos::ConflictError` (`409 withdrawal_idempotency_conflict`) con `e.existing_withdrawal_id` y `e.conflicting_fields` (array vacío `[]` por defecto en otros errores).

Crea reembolsos de facturas con una clave Payment. El servidor calcula el importe y lo devuelve como cadena decimal; no hay argumentos de importe ni de destino:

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

`full` devuelve todo el pago restante; `overpayment` devuelve todo el excedente restante. Para un pago de 120 sobre una factura de 100, estos valores son inicialmente 120 y 20. Una vez completado el reembolso del sobrepago, un nuevo reembolso completo devuelve 100. Los reembolsos y sus páginas son inmutables, incluidas sus cadenas decimales y el primer remitente.

Mantén la misma factura, modo y `external_order_id` al reintentar un resultado incierto. La creación devuelve 201 y una repetición idéntica devuelve 200; ambos producen un `Paymos::Refund`. Cambiar el modo con la misma clave lanza `Paymos::ConflictError` (409). Los ID de reembolso inexistentes o ajenos lanzan `Paymos::NotFoundError` (404). Los rangos de listado usan marcas de tiempo RFC 3339 y `paymos.refunds.each` ofrece la misma iteración acotada por cursor que las facturas. En sandbox, utiliza `paymos.refunds.simulate(refund.withdrawal_id, status: 'completed')` y vuelve a leer el reembolso. Los reembolsos tienen su propio listado y no aparecen en el listado habitual de retiros.

Un canal de pago es el conjunto reutilizable de direcciones de depósito de un pagador. Créalo, lee sus redes y luego consulta periódicamente el flujo de depósitos confirmados guardando el cursor:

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

Cuatro detalles que suelen causar problemas si se hacen suposiciones. Repetir el mismo `external_id` devuelve el **mismo** canal — `200` en lugar de `201`, y ambos cuerpos representan un canal, por lo que llamarlo en cada checkout es seguro: una repetición no crea un duplicado ni genera un error. El campo `address` de una red es `nil` hasta que termina su aprovisionamiento y nunca cambia una vez asignado, de modo que `nil` significa «todavía no», no «sin dirección». Un `minimum_deposit` en `nil` significa «no podemos cotizar un mínimo en este momento», nunca «no hay mínimo»: interpretarlo como cero hace que un comercio acepte un depósito por debajo del mínimo vigente que nunca se acreditará. Además, `next_cursor` nunca está vacío, ni siquiera en una página sin elementos: guárdalo y reanuda desde ahí, sin iterar hasta que sea `nil` como hace `each` con una lista, ya que ese bucle o gira infinitamente o se detiene en la primera página vacía dejando la conciliación retrasada en silencio. `confirmed_from` solo fija el límite inferior de la primera consulta; a partir de entonces, el cursor almacenado es el mecanismo de reanudación.

Los fallos de la API lanzan subclases tipadas de `Paymos::ApiError` y conservan el estado, los campos del problema, las cabeceras, el cuerpo de respuesta y `Retry-After`. Los ayudantes de cursor son diferidos, acotados y rechazan cursores repetidos.

Nunca expongas el secreto de la API en un navegador o aplicación móvil. Verifica las firmas de webhook contra el cuerpo exacto de la solicitud sin procesar antes de analizar el JSON.

```ruby
event = Paymos::WebhookVerifier.new(ENV.fetch("PAYMOS_WEBHOOK_SECRET"))
  .construct_event(request.env.fetch("HTTP_X_WEBHOOK_SIGNATURE"), request.body.read)
```

Cada evento `payment_channel.deposit.*` incluye un depósito completo de canal de pago en `data`; como `data` llega en forma de `Hash` plano, pásalo a `PaymentChannelDeposit.from` para obtener el mismo modelo tipado que devuelve el flujo de depósitos:

```ruby
case event.event_type
when "payment_channel.deposit.confirmed"
  deposit = Paymos::PaymentChannelDeposit.from(event.data)
  credit_deposit(deposit) if deposit.is_final # once per deposit.id, shared with the feed
end
```

El flujo de depósitos y el webhook de depósitos informan sobre los mismos depósitos, por lo que ambos deben pasar por un único `credit_deposit` identificado por el `id` propio del depósito (`pcd_...`). Ejemplo con la gema `pg` (`credited_deposits.deposit_id` como clave primaria):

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

`event.event_id` identifica una entrega, no un pago. Paymos crea un evento distinto, con su propio `event_id`, para cada endpoint de webhook suscrito al evento, y cada evento posterior sobre la misma factura o depósito también tiene su propio `event_id`. Almacena `event_id` para omitir solicitudes reentregadas, pero vincula los fondos y la entrega del pedido a la identidad de negocio: la factura/pedido para eventos de factura y el `id` del depósito para eventos de depósito. Escribe esa clave dentro de la misma transacción de base de datos que el cambio de pedido o saldo.

`confirming` y `reorged` son informativos y pueden llegar desordenados: un `confirming` puede aterrizar después de `confirmed` para el mismo depósito, y un `reorged` puede quedar sustituido por un `confirmed` posterior. Acredita únicamente al recibir `payment_channel.deposit.confirmed` con `is_final` en `true`, y nunca permitas que un evento informativo haga retroceder un depósito que ya sabes confirmado: acreditar en `confirming` libera bienes frente a fondos que una reorganización de cadena (reorg) aún puede revertir.

Se admite Ruby 3.1 o posterior. Consulta `conformance/contract.json` para el contrato de protocolo compartido entre lenguajes y https://paymos.io/es/docs/server-sdks para la guía completa de la API.

## 401 y 403 son problemas distintos

Un **401** significa que la credencial falta, tiene formato incorrecto o no se puede verificar: corrige la clave o el reloj de firma y deja de reintentar.

Un **403** significa que la credencial fue aceptada y otra regla rechazó la solicitud. Cubre dos situaciones muy distintas:

- **la clave no corresponde a esta llamada** — `payout_key_required`, `payment_key_required`, `forbidden`;
- **la clave es correcta, pero el estado de la cuenta o del proyecto no lo permite** — `whitelist_required`, `merchant_suspended`, `widget_inactive`, `terminal_not_enabled`, `not_sandbox`.

Un cliente que introduce una dirección de retiro que aún no está en la lista blanca pertenece al segundo caso: tus credenciales no tienen ningún fallo, y avisar al ingeniero de guardia por ellas es un error. Evalúa siempre el `code` del error antes de decidir qué hacer.

`Paymos::PermissionError` hereda de `Paymos::AuthenticationError`, por lo que un bloque `rescue` escrito antes de esta separación sigue capturando errores 403.
