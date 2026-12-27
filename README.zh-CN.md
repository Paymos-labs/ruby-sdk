# Paymos Ruby SDK — Ruby 稳定币支付 API 客户端

[English](README.md) | **简体中文** | [Русский](README.ru.md) | [Español](README.es.md) | [Deutsch](README.de.md) | [Türkçe](README.tr.md)

Paymos 商户 API 的官方 Ruby 客户端——覆盖账单、提现、退款、余额以及客户专属静态钱包与已确认充值记录流。其唯一的运行时依赖是 Ruby 官方的 `base64` gem（较新版本 Ruby 需单独引入）。

[![观看视频：10 分钟上手 Paymos API — 从沙盒到签名 Webhook](https://i.ytimg.com/vi/aHQfHszuRBo/maxresdefault.jpg)](https://www.youtube.com/watch?v=aHQfHszuRBo)

> **视频演示（1:22，含 6 种语言字幕）：** [在 YouTube 上观看](https://www.youtube.com/watch?v=aHQfHszuRBo)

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

### 商品明细项（`products[]`）

可传入可选关键字参数 `products:`（`1..50` 个 `Paymos::InvoiceProduct` 实例或 Hash），在托管收银台展示购买明细；省略 `products:` 或传入 `products: nil`，则以兼容的纯金额（`amount-only`）账单模式创建。每个 `Paymos::InvoiceProduct` 必须包含 `title:`（不超过 200 个 Unicode 标量值）、正整数 `quantity:` 以及十进制字符串 `unit_amount:`（计价币种与账单币种一致）；`description:`（纯文本，不超过 2000 个标量值）为可选关键字参数，值为 `nil` 时不会序列化到请求体中。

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

- **以 `amount` 为准：** `amount` 是精确的订单总额，服务端绝不会根据 `sum(quantity * unit_amount)` 重新计算。
- **首次成功重放：** 首次成功创建会将 `order.products` 固化在账单上。使用相同的 `external_order_id` 和未变更的 `(amount, currency, network)` 发起幂等重放时，即使 `products` 有变化，服务端也会返回 HTTP 200 以及原始的 `Paymos::Invoice` 和 `order.products`；若修改了 `(amount, currency, network)`，则会抛出 `Paymos::ConflictError`（`409 invoice_idempotency_conflict`）。历史账单及 `amount-only` 账单返回的 `order.products == nil`。
- **Webhook：** 签名后的账单 Webhook 不包含 `products` 字段。

所有响应均为不可变 Ruby 对象并附带完整的 RBS 类型签名（`sig/paymos.rbs`）；请求关键字参数保持符合 Ruby 习惯的 `snake_case`，直接对应 Paymos 协议字段。

### 目录查询、汇率与项目支付方式

```ruby
# 公开资产与网络目录 — GET /v1/catalog（不发送 API 密钥或 HMAC 请求头）
catalog = paymos.catalog.get

# 实时汇率 — GET /v1/rates（支持 pk_ 或 rk_ 密钥）
rates = paymos.rates.get(currency: %w[USDT USDC], fiat: %w[USD EUR])

# 项目支付方式与 payment_window_seconds — GET /v1/projects/{project_id}/payment-methods（需要 pk_ 密钥）
methods = paymos.projects.payment_methods("prj_...")
puts "#{methods.payment_window_seconds}s, #{methods.items.length} methods"
```

### 提现、费用预估与幂等校验

发起提现前，使用出款密钥（`rk_test_...` 或 `rk_live_...`）查询可用网络、最低限额、手续费以及目标地址的 `warm`/`cold` 预估：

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
    max_fee: "2.00" # 可选手续费上限
  )
rescue Paymos::ConflictError => e
  if e.code == "withdrawal_fee_exceeded"
    puts "#{e.actual_fee} > #{e.max_fee}"
  elsif e.code == "withdrawal_idempotency_conflict"
    puts "#{e.existing_withdrawal_id}: #{e.conflicting_fields.join(', ')}"
  end
  raise
end

# 广播上链后，提现列表条目包含可选的 tx_hash 与 explorer_url
page = paymos.withdrawals.list(status: [Paymos::WithdrawalStatus::COMPLETED], limit: 20)
page.items.each { |item| puts "#{item.withdrawal_id} #{item.tx_hash} #{item.explorer_url}" }
```

传入 `max_fee:` 可在实时手续费超过上限时直接拒绝出款（`409 withdrawal_fee_exceeded`，附带 `e.actual_fee` 与 `e.max_fee`）。`withdrawals.create` 在重放时严格校验参数：相同 `external_order_id:` 且参数完全一致返回 HTTP `200` 与 `Idempotent-Replayed: true`，参数不一致则抛出 `Paymos::ConflictError`（`409 withdrawal_idempotency_conflict`），可通过 `e.existing_withdrawal_id` 和 `e.conflicting_fields`（其他错误默认为空数组 `[]`）查看冲突详情。

使用 `Payment` 密钥发起账单退款。退款金额由服务端计算并以十进制字符串返回，调用时无需传入金额或目标地址参数：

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

`full` 会退回全部剩余已付金额；`overpayment` 会退回全部剩余超付金额。例如，针对 100 的账单实际支付了 120，则两种模式初始分别对应 120 和 20；在超付退款完成后，再发起一次全额退款会退回 100。退款对象及其分页结果均为不可变对象，包含十进制金额字符串及首次付款方地址。

请求结果不确定需要重试时，请保持相同的账单 ID、退款模式和 `external_order_id`。首次创建返回 201，完全一致的重放返回 200，两者均返回 `Paymos::Refund`；在相同幂等键下更改退款模式会抛出 `Paymos::ConflictError`（409）。不存在或不属于当前商户的退款 ID 会抛出 `Paymos::NotFoundError`（404）。列表时间范围使用 RFC 3339 时间戳，`paymos.refunds.each` 提供与账单相同的有界游标遍历。在沙盒环境中，可调用 `paymos.refunds.simulate(refund.withdrawal_id, status: 'completed')`，随后重新查询该退款。退款拥有独立列表，不会出现在普通提现列表中。

支付通道（Payment Channel）是为单个付款方分配的一组可长期复用的充值地址。创建通道、读取各网络地址，随后轮询已确认充值记录流并持久化游标：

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

接入时容易踩坑的四个细节：重复传入相同的 `external_id` 会返回**同一个**通道——状态码是 `200` 而非 `201`，两种响应体都是通道对象，因此每次结账直接调用都是安全的，既不会重复创建也不会报错。某个网络通道的 `address` 在地址分配完成前为 `nil`，一旦生成便永不变更，因此 `nil` 表示“尚未就绪”，而不是“无地址”。`minimum_deposit` 为 `nil` 表示“当前无法给出最小充值额报价”，绝不代表“没有最低限额”——把它当成 0 会导致商户接受低于实时最小额度的充值，而这类充值不会被入账。最后，`next_cursor` 永远不为空，即便该页没有任何数据也是如此：请保存它并在下次轮询时从该游标继续，切勿像 `each` 遍历列表那样循环到 `nil` 为止，因为这样的循环要么无限空转，要么在遇到第一个空闲页时提前退出，导致对账在不知不觉中落后。`confirmed_from` 仅用于首次轮询的下界过滤；之后均以保存的游标作为续传机制。

API 请求失败时抛出强类型的 `Paymos::ApiError` 子类异常，完整保留状态码、问题详情字段、响应头、响应体以及 `Retry-After`。游标辅助方法支持惰性、有界遍历，并会拒绝重复出现的游标。

切勿在浏览器或移动端应用中暴露 API Secret。请在解析 JSON 之前，针对精确的原始请求体执行 Webhook 签名验证。

```ruby
event = Paymos::WebhookVerifier.new(ENV.fetch("PAYMOS_WEBHOOK_SECRET"))
  .construct_event(request.env.fetch("HTTP_X_WEBHOOK_SIGNATURE"), request.body.read)
```

每个 `payment_channel.deposit.*` 事件的 `data` 字段都包含完整的支付通道充值对象；由于 `data` 默认以普通 Hash 返回，将其传入 `PaymentChannelDeposit.from` 即可得到与充值记录流一致的强类型模型：

```ruby
case event.event_type
when "payment_channel.deposit.confirmed"
  deposit = Paymos::PaymentChannelDeposit.from(event.data)
  credit_deposit(deposit) if deposit.is_final # once per deposit.id, shared with the feed
end
```

充值记录流与充值 Webhook 上报的是同一批充值，因此两条路径都应统一走同一个以充值自身 `id`（`pcd_...`）作为幂等键的 `credit_deposit`。下面给出基于 `pg` gem 的参考实现（`credited_deposits.deposit_id` 为主键）：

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

`event.event_id` 标识的是单次投递，而非单笔资金入账。Paymos 会为每个订阅了该事件的 Webhook 端点生成各自独立的事件及其专属 `event_id`，同一账单或充值后续触发的每个事件也都有各自的 `event_id`。你可以保存 `event_id` 来跳过重复投递的请求，但资金入账与订单履约必须以业务实体作为唯一键：账单事件对应账单/订单，充值事件对应充值自身的 `id`，并将该键的写入与订单或余额变更放在同一个数据库事务中。

`confirming` 与 `reorged` 均为提示性事件，且可能乱序到达——同一笔充值的 `confirming` 可能晚于 `confirmed` 到达，`reorged` 也可能被后续的 `confirmed` 覆盖。仅在收到 `payment_channel.deposit.confirmed` 且 `is_final` 为 `true` 时执行入账，并禁止提示性事件回退已确认的充值状态：在 `confirming` 阶段提前入账发货，意味着遇到区块重组（reorg）时资金仍可能被回滚。

支持 Ruby 3.1 及以上版本。跨语言共享协议契约请参阅 `conformance/contract.json`，完整 API 指南请参阅 https://paymos.io/zh-hans/docs/server-sdks。

## 401 与 403 是两类截然不同的问题

**401** 表示凭证缺失、格式有误或无法验证——请检查密钥或签名时钟，并立即停止重试。

**403** 表示凭证本身已通过校验，但被其他规则拒绝。它涵盖两种完全不同的场景：

- **当前接口用错了密钥类型** — `payout_key_required`、`payment_key_required`、`forbidden`；
- **密钥本身没问题，但账户或项目状态不允许该操作** — `whitelist_required`、`merchant_suspended`、`widget_inactive`、`terminal_not_enabled`、`not_sandbox`。

客户填入一个尚未加入白名单的提现地址就属于第二种情况：你的 API 凭证没有任何问题，此时把值班工程师叫醒去排查密钥只会南辕北辙。决定如何处理前，务必先根据错误 `code` 分支判断。

`Paymos::PermissionError` 继承自 `Paymos::AuthenticationError`，因此在此拆分之前编写的 `rescue` 块依然可以捕获 403。
