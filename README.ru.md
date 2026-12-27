# Paymos Ruby SDK

[English](README.md) | [简体中文](README.zh-CN.md) | **Русский** | [Español](README.es.md) | [Deutsch](README.de.md) | [Türkçe](README.tr.md)

Официальный Ruby-клиент для Paymos Merchant API: счета, выводы, возвраты, балансы, а также статические кошельки для клиентов и лента подтверждённых депозитов. Единственная зависимость во время выполнения — официальный гем `base64` (в современных версиях Ruby подключается отдельно).

[![Видео: быстрый старт с Paymos API за 10 минут — от песочницы до подписанных вебхуков](https://i.ytimg.com/vi/aHQfHszuRBo/maxresdefault.jpg)](https://www.youtube.com/watch?v=aHQfHszuRBo)

> **Видеообзор (1:22, субтитры на 6 языках):** [Смотреть на YouTube](https://www.youtube.com/watch?v=aHQfHszuRBo)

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

### Позиции товаров (`products[]`)

Передайте необязательный параметр `products:` (`1..50` экземпляров `Paymos::InvoiceProduct` или Hash), чтобы показать состав заказа на странице оплаты, либо пропустите `products:` / передайте `products: nil` для совместимого счёта только с суммой (`amount-only`). Для каждого `Paymos::InvoiceProduct` обязательны `title:` (не больше 200 скалярных значений Unicode), положительное целое `quantity:` и десятичная строка `unit_amount:` (в валюте счёта). Необязательный параметр `description:` (обычный текст, не больше 2000 скаляров) не отправляется в запросе, если равен `nil`.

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

- **Итоговая сумма берётся из `amount`:** `amount` задаёт точную сумму заказа и никогда не пересчитывается из `sum(quantity * unit_amount)`.
- **Повтор после первого успешного создания:** первый успешный вызов `create` фиксирует `order.products` на счёте. Повторный запрос с тем же `external_order_id` и неизменными `(amount, currency, network)` вернёт HTTP 200 с исходными `Paymos::Invoice` и `order.products`, даже если список `products` поменялся. Если изменить `(amount, currency, network)`, SDK выбросит `Paymos::ConflictError` (`409 invoice_idempotency_conflict`). Старые счета и счета `amount-only` возвращают `order.products == nil`.
- **Вебхуки:** подписанные вебхуки по счетам не содержат поле `products`.

Ответы возвращаются как неизменяемые Ruby-объекты с документированными RBS-сигнатурами (`sig/paymos.rbs`). Именованные аргументы запросов остаются в привычном `snake_case` и напрямую совпадают с сетевым контрактом Paymos.

### Каталог, курсы и методы оплаты

```ruby
# Публичный каталог активов и сетей — GET /v1/catalog (без API-ключа и HMAC-заголовков)
catalog = paymos.catalog.get

# Актуальные курсы — GET /v1/rates (ключ pk_ или rk_)
rates = paymos.rates.get(currency: %w[USDT USDC], fiat: %w[USD EUR])

# Методы оплаты проекта и payment_window_seconds — GET /v1/projects/{project_id}/payment-methods (ключ pk_)
methods = paymos.projects.payment_methods("prj_...")
puts "#{methods.payment_window_seconds}s, #{methods.items.length} methods"
```

### Выводы, оценка комиссии и идемпотентность

С ключом выплат (`rk_test_...` или `rk_live_...`) проверьте доступные сети, минимумы, комиссии и оценку адреса (`warm`/`cold`) до создания вывода:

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
    max_fee: "2.00" # необязательный потолок комиссии
  )
rescue Paymos::ConflictError => e
  if e.code == "withdrawal_fee_exceeded"
    puts "#{e.actual_fee} > #{e.max_fee}"
  elsif e.code == "withdrawal_idempotency_conflict"
    puts "#{e.existing_withdrawal_id}: #{e.conflicting_fields.join(', ')}"
  end
  raise
end

# После отправки транзакции элементы списка содержат tx_hash и explorer_url
page = paymos.withdrawals.list(status: [Paymos::WithdrawalStatus::COMPLETED], limit: 20)
page.items.each { |item| puts "#{item.withdrawal_id} #{item.tx_hash} #{item.explorer_url}" }
```

Аргумент `max_fee:` отклонит вывод с кодом `409 withdrawal_fee_exceeded` (`e.actual_fee`, `e.max_fee`), если текущая комиссия сети превысит заданный предел. В `withdrawals.create` при повторе действует строгая проверка параметров: тот же `external_order_id:` с прежними параметрами вернёт HTTP `200` и заголовок `Idempotent-Replayed: true`, а изменённые параметры поднимут `Paymos::ConflictError` (`409 withdrawal_idempotency_conflict`) с `e.existing_withdrawal_id` и `e.conflicting_fields` (пустой массив `[]` по умолчанию для остальных ошибок).

Возвраты по счетам создаются с `Payment`-ключом. Сумму вычисляет сервер и возвращает её в виде десятичной строки — аргументов для суммы и адреса получателя нет:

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

Режим `full` возвращает весь оставшийся платёж, а `overpayment` — всю оставшуюся переплату. Если по счёту на 100 пришло 120, сначала эти суммы равны 120 и 20. После завершения возврата переплаты новый полный возврат вернёт 100. Объекты возвратов и их страницы неизменяемы, включая десятичные строки сумм и адрес первого отправителя.

Повторяя запрос с неясным исходом, передавайте те же `invoice_id`, режим и `external_order_id`. Первое создание вернёт 201, точный повтор — 200; в обоих случаях вернётся `Paymos::Refund`. Смена режима под тем же ключом вызывает `Paymos::ConflictError` (409). Несуществующий или чужой идентификатор возврата вызывает `Paymos::NotFoundError` (404). Интервалы для списка задаются в формате RFC 3339, а `paymos.refunds.each` даёт такой же ограниченный обход по курсору, как и для счетов. В песочнице вызовите `paymos.refunds.simulate(refund.withdrawal_id, status: 'completed')`, а затем повторно прочитайте возврат. У возвратов отдельный список — в общий список выводов они не попадают.

Платёжный канал — набор постоянных адресов для пополнения, закреплённый за одним плательщиком. Создайте канал, прочитайте доступные сети, затем опрашивайте ленту подтверждённых депозитов и сохраняйте курсор:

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

Четыре детали, на которых легко ошибиться, если гадать. Повторный вызов с тем же `external_id` возвращает **тот же** канал — код `200` вместо `201`, а в теле в обоих случаях лежит канал. Вызывать создание при каждом чекауте безопасно: повтор не плодит дублей и не считается ошибкой. Поле `address` у сети остаётся `nil`, пока адрес не выделен, и после появления уже не меняется: `nil` означает «ещё не готов», а не «адреса нет». Значение `minimum_deposit == nil` означает «сейчас невозможно рассчитать минимальный депозит», а не «минимума нет» — если принять его за ноль, плательщик отправит сумму ниже актуального порога, и такой депозит не зачислится. Наконец, `next_cursor` никогда не бывает пустым, даже на пустой странице: сохраняйте его и продолжайте с него при следующем опросе. Не крутите цикл до `nil`, как это делает `each` для списков: лента бесконечна, поэтому такой цикл либо повиснет навсегда, либо остановится на первой пустой странице и незаметно оставит сверку позади. `confirmed_from` задаёт нижнюю границу только для самого первого запроса, а дальше продолжение всегда идёт по сохранённому курсору.

При ошибках API выбрасываются типизированные подклассы `Paymos::ApiError` с сохранением HTTP-статуса, полей описания проблемы, заголовков, тела ответа и `Retry-After`. Хелперы курсоров работают лениво, ограничены по числу страниц и отклоняют повторяющийся курсор.

Никогда не передавайте секретный ключ API в браузер или мобильное приложение. Проверяйте подписи вебхуков по точным исходным байтам тела запроса до разбора JSON.

```ruby
event = Paymos::WebhookVerifier.new(ENV.fetch("PAYMOS_WEBHOOK_SECRET"))
  .construct_event(request.env.fetch("HTTP_X_WEBHOOK_SIGNATURE"), request.body.read)
```

Каждое событие `payment_channel.deposit.*` несёт полный объект депозита платёжного канала в поле `data`. Поскольку `data` приходит как обычный `Hash`, передайте его в `PaymentChannelDeposit.from`, чтобы получить ту же типизированную модель, что возвращает лента депозитов:

```ruby
case event.event_type
when "payment_channel.deposit.confirmed"
  deposit = Paymos::PaymentChannelDeposit.from(event.data)
  credit_deposit(deposit) if deposit.is_final # once per deposit.id, shared with the feed
end
```

Лента депозитов и вебхуки по депозитам сообщают об одних и тех же поступлениях, поэтому оба потока должны приходить в один метод `credit_deposit` с дедупликацией по собственному `id` депозита (`pcd_...`). Пример с гемом `pg` (`credited_deposits.deposit_id` — первичный ключ):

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

`event.event_id` обозначает конкретную доставку, а не платёж. Paymos создаёт отдельное событие со своим `event_id` для каждого подписанного вебхук-эндпоинта, и каждое следующее событие по тому же счёту или депозиту тоже получает новый `event_id`. Сохраняйте `event_id`, чтобы пропускать повторно доставленные запросы, но привязывайте зачисление средств и выдачу заказа к бизнес-идентификатору: счёту/заказу для событий по счетам и `id` депозита для событий по депозитам. Записывайте этот ключ в той же транзакции БД, где обновляется заказ или баланс.

События `confirming` и `reorged` носят информационный характер и могут приходить не по порядку: `confirming` способен дойти уже после `confirmed` по тому же депозиту, а за `reorged` может прийти более поздний `confirmed`. Зачисляйте средства только по `payment_channel.deposit.confirmed` с `is_final == true` и не позволяйте информационным событиям откатывать статус уже подтверждённого депозита: выдача товара по `confirming` оставляет риск отката при реорганизации цепи (reorg).

Поддерживается Ruby 3.1 и выше. Общий кросс-языковой контракт протокола описан в `conformance/contract.json`, а полное руководство по API — на https://paymos.io/ru/docs/server-sdks.

## 401 и 403 — разные проблемы

**401** означает, что учётные данные отсутствуют, повреждены или не проходят проверку подписи — проверьте ключ или синхронизацию часов и остановите повторы.

**403** означает, что ключ принят, но в операции отказано по другой причине. Сюда попадают две принципиально разные ситуации:

- **для этого вызова нужен другой тип ключа** — `payout_key_required`, `payment_key_required`, `forbidden`;
- **с ключом всё в порядке, но состояние аккаунта или проекта запрещает запрос** — `whitelist_required`, `merchant_suspended`, `widget_inactive`, `terminal_not_enabled`, `not_sandbox`.

Если клиент указал адрес вывода, которого ещё нет в белом списке, — это второй случай: с вашими ключами всё нормально, и будить дежурного инженера из-за учётных данных незачем. Перед тем как реагировать на ошибку, всегда проверяйте поле `code`.

`Paymos::PermissionError` наследуется от `Paymos::AuthenticationError`, поэтому `rescue`, написанный до этого разделения, по-прежнему перехватывает 403.
