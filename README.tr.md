# Paymos Ruby SDK

[English](README.md) | [简体中文](README.zh-CN.md) | [Русский](README.ru.md) | [Español](README.es.md) | [Deutsch](README.de.md) | **Türkçe**

Paymos Merchant API için resmî Ruby istemcisi — faturalar, çekimler, iadeler, bakiyeler ve onaylı yatırma akışıyla müşteriye özel statik cüzdanlar. Tek çalışma zamanı bağımlılığı Ruby'nin resmî `base64` gem'idir (modern Ruby sürümlerinde ayrı olarak gerekir).

[![İzleyin: 10 Dakikada Paymos API Hızlı Başlangıç — Sandbox'tan İmzalı Webhook'lara](https://i.ytimg.com/vi/aHQfHszuRBo/maxresdefault.jpg)](https://www.youtube.com/watch?v=aHQfHszuRBo)

> **Video anlatım (1:22, 6 dilde altyazılı):** [YouTube'da izleyin](https://www.youtube.com/watch?v=aHQfHszuRBo)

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

### Ürün kalemleri (`products[]`)

Barındırılan ödeme sayfasında satın alma ayrıntılarını göstermek için isteğe bağlı `products:` (`1..50` adet `Paymos::InvoiceProduct` örneği veya `Hash`) geçin veya uyumlu, yalnızca tutar içeren (`amount-only`) bir fatura için `products:` parametresini atlayın / `products: nil` geçin. Her `Paymos::InvoiceProduct` için `title:` (<= 200 Unicode skaler değeri), pozitif tam sayı `quantity:` ve ondalık dize `unit_amount:` (fatura para biriminde) zorunludur; `description:` (düz metin, <= 2000 skaler) isteğe bağlı bir anahtar sözcük argümanıdır ve `nil` olduğunda istek gövdesine dâhil edilmez.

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

- **Yetkili `amount`:** `amount`, siparişin kesin toplam tutarıdır ve asla `sum(quantity * unit_amount)` üzerinden yeniden hesaplanmaz.
- **İlk başarı tekrarı:** İlk başarılı oluşturma çağrısı, fatura üzerindeki `order.products` alanını sabitler. Aynı `external_order_id` değerini değişmemiş `(amount, currency, network)` ile yeniden göndermek, `products` değişmiş olsa bile orijinal `Paymos::Invoice` ve `order.products` ile HTTP 200 döndürür; `(amount, currency, network)` alanlarını değiştirmek ise `Paymos::ConflictError` (`409 invoice_idempotency_conflict`) fırlatır. Eski ve `amount-only` faturalar `order.products == nil` döndürür.
- **Webhook'lar:** İmzalı fatura webhook'ları `products` alanını içermez.

Yanıtlar, belgelenmiş RBS imzalarına (`sig/paymos.rbs`) sahip değiştirilemez (immutable) Ruby nesneleridir; istek anahtar sözcükleri Ruby alışkanlığına uygun `snake_case` olarak kalır ve doğrudan Paymos iletim sözleşmesine dönüştürülür.

### Katalog, kurlar ve ödeme yöntemleri

```ruby
# Herkese açık varlık ve ağ kataloğu — GET /v1/catalog (API anahtarı veya HMAC başlığı olmadan)
catalog = paymos.catalog.get

# Güncel kurlar — GET /v1/rates (Payment pk_ veya Payout rk_ anahtarı)
rates = paymos.rates.get(currency: %w[USDT USDC], fiat: %w[USD EUR])

# Proje ödeme yöntemleri ve payment_window_seconds — GET /v1/projects/{project_id}/payment-methods (pk_ anahtarı)
methods = paymos.projects.payment_methods("prj_...")
puts "#{methods.payment_window_seconds}s, #{methods.items.length} methods"
```

### Çekimler, komisyon tahmini ve idempotans

Çekim oluşturmadan önce bir Payout anahtarıyla (`rk_test_...` veya `rk_live_...`) uygun ağları, alt limitleri, komisyonları ve `warm`/`cold` hedef tahminini kontrol edin:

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
    max_fee: "2.00" # isteğe bağlı komisyon tavanı
  )
rescue Paymos::ConflictError => e
  if e.code == "withdrawal_fee_exceeded"
    puts "#{e.actual_fee} > #{e.max_fee}"
  elsif e.code == "withdrawal_idempotency_conflict"
    puts "#{e.existing_withdrawal_id}: #{e.conflicting_fields.join(', ')}"
  end
  raise
end

# Çekim ağa yayınlandıktan sonra liste öğelerinde tx_hash ve explorer_url yer alır
page = paymos.withdrawals.list(status: [Paymos::WithdrawalStatus::COMPLETED], limit: 20)
page.items.each { |item| puts "#{item.withdrawal_id} #{item.tx_hash} #{item.explorer_url}" }
```

`max_fee:` tanımlandığında canlı ağ komisyonu tavanı aşarsa işlem `409 withdrawal_fee_exceeded` (`e.actual_fee`, `e.max_fee`) ile reddedilir. `withdrawals.create` tekrarda parametreleri sıkı biçimde doğrular: aynı `external_order_id:` ve birebir aynı parametrelerle tekrar çağrı HTTP `200` ile `Idempotent-Replayed: true` döndürür; farklı parametrelerde `Paymos::ConflictError` (`409 withdrawal_idempotency_conflict`, `e.existing_withdrawal_id` ve diğer hatalarda varsayılan olarak `[]` dönen `e.conflicting_fields`) fırlatılır.

Fatura iadelerini bir Payment anahtarıyla oluşturun. Sunucu tutarı hesaplar ve ondalık dize olarak döndürür; tutar veya hedef adres argümanı yoktur:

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

`full` kalan ödemenin tamamını, `overpayment` ise kalan fazla ödemenin tamamını iade eder. 100 tutarındaki bir faturaya yapılan 120'lik ödemede bunlar başlangıçta 120 ve 20 olur. Fazla ödeme iadesi tamamlandıktan sonra yeni bir tam iade 100 döndürür. İadeler ve listeleme sayfaları, ondalık dizeleri ve ilk gönderici bilgisi dâhil değiştirilemezdir.

Sonucu belirsiz bir isteği yeniden denerken aynı faturayı, modu ve `external_order_id` değerini koruyun. Oluşturma 201, birebir tekrar 200 döndürür; her ikisi de bir `Paymos::Refund` verir. Aynı anahtar altında modu değiştirmek `Paymos::ConflictError` (409) fırlatır. Bulunmayan veya başka bir hesaba ait iade kimlikleri `Paymos::NotFoundError` (404) fırlatır. Listeleme aralıkları RFC 3339 zaman damgaları kullanır ve `paymos.refunds.each`, faturalardakiyle aynı sınırlı imleç yinelemesini sunar. Sandbox ortamında `paymos.refunds.simulate(refund.withdrawal_id, status: 'completed')` çağrısını yapın, ardından iadeyi tekrar okuyun. İadelerin kendi listesi vardır ve normal çekim listesinde görünmezler.

Ödeme kanalı, tek bir ödeyiciye ait yeniden kullanılabilir yatırma adresleri kümesidir. Kanalı oluşturun, ağlarını okuyun, ardından onaylı yatırma akışını düzenli olarak sorgulayıp imleci kaydedin:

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

Varsayımla hareket eden entegratörlerin takıldığı dört nokta vardır. Aynı `external_id` ile tekrar çağrı yapmak **aynı** kanalı döndürür — `201` yerine `200` döner ve her iki yanıt gövdesi de kanaldır; bu nedenle her ödeme adımında çağırmak güvenlidir, tekrar çağrı ne kopya oluşturur ne de hata verir. Bir ağın `address` alanı, o ağın provizyonu tamamlanana kadar `nil` kalır ve atandıktan sonra asla değişmez; dolayısıyla `nil`, "adres yok" değil "henüz hazır değil" anlamına gelir. `nil` bir `minimum_deposit` değeri hiçbir zaman "alt limit yok" demek değildir, "şu anda minimum tutar belirlenemiyor" demektir — bunu sıfır gibi okumak, üye iş yerinin canlı minimum tutarın altında kalan ve asla hesaba geçmeyecek bir yatırmayı kabul etmesine yol açar. Ayrıca `next_cursor`, öğe içermeyen bir sayfada bile asla boş değildir: bunu saklayın ve sonraki sorguda buradan devam edin; `each` metodunun bir listeyi bitirdiği gibi `nil` olana kadar döngü kurmayın, çünkü böyle bir döngü ya sonsuza dek döner ya da ilk boş sayfada durarak mutabakatı sessizce geride bırakır. `confirmed_from` yalnızca ilk sorgunun alt sınırıdır; sonrasında devam etme mekanizması saklanan imleçtir.

API hataları, tipli `Paymos::ApiError` alt sınıfları fırlatır ve durum kodunu, sorun alanlarını, başlıkları, yanıt gövdesini ve `Retry-After` değerini korur. İmleç yardımcıları tembeldir (lazy), sınırlıdır ve tekrarlanan bir imleci reddeder.

API gizli anahtarını asla bir tarayıcıda veya mobil uygulamada açığa çıkarmayın. JSON ayrıştırmadan önce webhook imzalarını tam olarak ham istek gövdesine karşı doğrulayın.

```ruby
event = Paymos::WebhookVerifier.new(ENV.fetch("PAYMOS_WEBHOOK_SECRET"))
  .construct_event(request.env.fetch("HTTP_X_WEBHOOK_SIGNATURE"), request.body.read)
```

Her `payment_channel.deposit.*` olayı `data` alanında tam bir ödeme kanalı yatırması taşır; `data` düz bir `Hash` olarak döndüğü için, yatırma akışının döndürdüğü aynı tipli modeli elde etmek üzere bunu `PaymentChannelDeposit.from` metoduna geçin:

```ruby
case event.event_type
when "payment_channel.deposit.confirmed"
  deposit = Paymos::PaymentChannelDeposit.from(event.data)
  credit_deposit(deposit) if deposit.is_final # once per deposit.id, shared with the feed
end
```

Yatırma akışı ve yatırma webhook'u aynı yatırma işlemlerini bildirir; bu nedenle her ikisi de yatırma işleminin kendi `id` (`pcd_...`) değeriyle anahtarlanan tek bir `credit_deposit` metodundan geçmelidir. `pg` gem'i ile örnek bir taslak (`credited_deposits.deposit_id` birincil anahtardır):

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

`event.event_id` tek bir ödemeyi değil, tek bir teslimatı tanımlar. Paymos, olaya abone olan her webhook uç noktası için kendi `event_id` değerine sahip ayrı bir olay oluşturur ve aynı fatura ya da yatırmaya ilişkin sonraki her olayın da kendi `event_id` değeri olur. Yeniden gönderilen bir isteği atlamak için `event_id` değerini saklayın, ancak bakiye kaydını ve sipariş teslimini iş kimliğine bağlayın: fatura olayları için fatura/sipariş, yatırma olayları için yatırma `id` değeri. Bu anahtarı sipariş veya bakiye güncellemesiyle aynı veritabanı işlemi (transaction) içinde yazın.

`confirming` ve `reorged` bilgilendirme amaçlıdır ve sırasız ulaşabilir — aynı yatırma için `confirming`, `confirmed` olayından sonra gelebilir ve bir `reorged` olayı daha sonraki bir `confirmed` ile geçersiz kılınabilir. Yalnızca `is_final` değeri `true` olan `payment_channel.deposit.confirmed` olayında bakiye ekleyin ve bilgilendirme amaçlı bir olayın zaten onaylandığını bildiğiniz bir yatırmayı geri almasına asla izin vermeyin: `confirming` aşamasında bakiye eklemek, bir zincir yeniden düzenlemesinin (reorg) hâlâ geri alabileceği fonlar karşılığında ürün teslim etmek anlamına gelir.

Ruby 3.1 veya daha yeni sürümler desteklenir. Diller arası ortak protokol sözleşmesi için `conformance/contract.json` dosyasına, tam API kılavuzu için https://paymos.io/tr/docs/server-sdks adresine bakın.

## 401 ve 403 farklı sorunlardır

**401**, kimlik bilgisinin eksik, bozuk veya doğrulanamaz olduğu anlamına gelir — anahtarı ya da imzalama saatini düzeltin ve yeniden denemeyi durdurun.

**403**, kimlik bilgisinin kabul edildiği ancak başka bir kuralın isteği reddettiği anlamına gelir. Çok farklı iki durumu kapsar:

- **bu çağrı için yanlış anahtar türü kullanılmıştır** — `payout_key_required`, `payment_key_required`, `forbidden`;
- **anahtar doğrudur ancak hesap veya proje durumu izin vermemektedir** — `whitelist_required`, `merchant_suspended`, `widget_inactive`, `terminal_not_enabled`, `not_sandbox`.

Bir müşterinin henüz beyaz listede (whitelist) olmayan bir çekim adresi girmesi ikinci duruma girer: kimlik bilgilerinizde hiçbir sorun yoktur ve bunun için nöbetçi mühendisi uyandırmak yanlış bir adımdır. Ne yapacağınıza karar vermeden önce her zaman hata `code` değerine göre dallanın.

`Paymos::PermissionError`, `Paymos::AuthenticationError` sınıfından türediği için bu ayrım öncesinde yazılmış bir `rescue` bloğu 403 hatalarını yakalamaya devam eder.
