# frozen_string_literal: true

require 'json'
require 'minitest/autorun'
require_relative '../lib/paymos'
require_relative 'payment_channel_fixtures'

module RefundConformanceFixtures
  private

  def withdrawal_json
    JSON.generate(
      withdrawal_id: 'wdr_1', external_order_id: 'payout_1', status: 'created',
      is_final: false, is_test: true, amount: '5.00', currency: 'USDT', network: 'tron',
      destination_address: 'address', created_at: 1_700_000_000
    )
  end

  def contract_route_body(contract, method, path)
    vectors = contract.fetch('vectors')
    list_paths = %w[/v1/invoices /v1/withdrawals /v1/refunds /v1/payment-channels]
    return '{"items":[],"next_cursor":null}' if method == 'GET' && list_paths.include?(path)

    case path
    when '/v1/time' then '{"server_time":1700000000}'
    when '/v1/catalog' then JSON.generate(vectors.dig('catalog', 'get', 'response'))
    when '/v1/rates' then JSON.generate(vectors.dig('rates', 'get', 'response'))
    when '/v1/withdrawals/options' then JSON.generate(vectors.dig('withdrawals', 'options', 'response'))
    when '/v1/withdrawals/estimate' then JSON.generate(vectors.dig('withdrawals', 'estimate', 'response'))
    when '/v1/balances' then '[]'
    when '/v1/payment-channel-deposits' then '{"items":[],"next_cursor":"cur_1"}'
    else dynamic_route_body(vectors, path)
    end
  end

  def dynamic_route_body(vectors, path)
    return JSON.generate(vectors.dig('projects', 'payment_methods', 'response')) if path.end_with?('/payment-methods')

    if path.include?('payment-channel-deposits') || path.end_with?('simulate-deposit')
      return payment_channel_deposit_json
    end

    return payment_channel_json if path.include?('payment-channels')
    return invoice_json if path.include?('invoice')

    if path.include?('refunds')
      return JSON.generate(
        JSON.parse(withdrawal_json).merge(invoice_id: 'inv_1', mode: 'full', first_sender: 'address')
      )
    end

    withdrawal_json
  end
end

class SignatureConformanceTest < Minitest::Test
  include PaymentChannelFixtures
  include RefundConformanceFixtures

  CONTRACT = JSON.parse(File.read(File.expand_path('../conformance/contract.json', __dir__)))

  def test_signing_and_query_vectors
    post = CONTRACT.fetch('vectors').fetch('post_signing')
    value = Paymos::Signing.string_to_sign(
      post['timestamp'], post['method'], post['path'], post['query'], post['body']
    )
    assert_equal post['signature'], Paymos::Signing.sign(post['api_secret'], value)
    assert_equal post['authorization'],
                 Paymos::Signing.authorization(
                   post['api_key'], post['api_secret'], post['timestamp'], post['method'], post['path'],
                   post['query'], post['body']
                 )

    # An absent body signs an EMPTY last segment, never sha256(''). This vector is a POST, so an
    # SDK that shortcuts on the method ('only GET is empty') fails here.
    empty = CONTRACT.fetch('vectors').fetch('post_empty_body_signing')
    assert_equal empty['authorization'],
                 Paymos::Signing.authorization(
                   empty['api_key'], empty['api_secret'], empty['timestamp'], empty['method'],
                   empty['path'], empty['query'], empty['body']
                 )

    query = Paymos::Signing.query(status: %w[paid_over paid], project_id: 'prj/a', limit: 50)
    assert_equal CONTRACT.dig('vectors', 'get_query_signing', 'query'), query
    assert_equal 'a%20b%2F%2A~', Paymos::Signing.path_segment('a b/*~')
  end

  def test_problem_details_uses_top_level_code
    vector = CONTRACT.dig('vectors', 'problem_details', 'multi')
    error = Paymos.api_error(400, JSON.generate(vector))

    assert_equal 'validation_failed', error.code
    assert_nil error.field
    assert_equal 'field_required', error.errors.first['code']
  end

  def test_all_contract_routes_are_exposed_and_signed
    calls = []
    transport = lambda do |method, url, headers, body, _timeout|
      calls << [method, URI(url).request_uri, headers, body]
      response_body = contract_route_body(CONTRACT, method, URI(url).path)
      Paymos::Response.new(status: 200, body: response_body, headers: {})
    end
    client = Paymos::Client.new(api_key: 'pk', api_secret: 'sk', transport:, clock: -> { 1_700_000_000 })

    client.system.time
    client.catalog.get
    client.rates.get(currency: %w[USDT USDC], fiat: 'USD')
    client.projects.payment_methods('prj_1')
    client.invoices.create(project_id: 'prj_1', amount: '10.00', currency: 'USD', external_order_id: 'order_1')
    client.invoices.get('id')
    client.invoices.list(status: %w[paid confirming])
    client.invoices.cancel('id', reason: 'merchant request')
    client.invoices.confirm_payment('id', currency: 'USDT', network: 'TRON')
    client.invoices.simulate_payment('id', stage: 'paid')
    client.withdrawals.options
    client.withdrawals.estimate(currency: 'USDT', network: 'TRC20',
                                destination_address: 'TF5sU8ARfUXFwxrdHoQbnU8iEtmkuG8Mpk', amount: '10')
    client.withdrawals.create(destination_address: 'address', network: 'tron', currency: 'USDT', amount: '10.00',
                              external_order_id: 'payout_1')
    client.withdrawals.get('id')
    client.withdrawals.list(status: 'created')
    client.withdrawals.cancel('id', reason: 'merchant request')
    client.withdrawals.simulate_completion('id')
    client.refunds.create(invoice_id: 'inv_1', mode: 'full', external_order_id: 'refund_1')
    client.refunds.list(invoice_id: 'inv_1')
    client.refunds.get('id')
    client.refunds.simulate('id', status: 'completed')
    client.payment_channels.create(project_id: 'prj_1', external_id: 'customer-42')
    client.payment_channels.get('id')
    client.payment_channels.list(status: 'active')
    client.payment_channels.block('id')
    client.payment_channels.unblock('id')
    client.payment_channels.simulate_deposit('id', amount: '100.00', currency: 'USDT', network: 'TRC20')
    client.payment_channel_deposits.read(limit: 10)
    client.payment_channel_deposits.get('id')
    client.balances.get

    expected = CONTRACT.fetch('resources').values.flatten.map do |route|
      [route['method'], route['path'].gsub('{id}', 'id').gsub('{project_id}', 'prj_1')]
    end
    actual = calls.map { |method, path, _headers, _body| [method, path.split('?', 2).first] }
    assert_equal 30, actual.length
    assert_equal expected.sort, actual.sort
    anonymous_paths = %w[/v1/catalog /v1/time]
    signed_calls = calls.reject { |_m, path, _h, _b| anonymous_paths.include?(path.split('?', 2).first) }
    assert(signed_calls.all? { |_m, _p, headers, _b| headers['Authorization'].start_with?('HMAC-SHA256 pk:') })
    catalog_call = calls.find { |_m, path, _h, _b| path.split('?', 2).first == '/v1/catalog' }
    refute_nil catalog_call
    refute catalog_call[2].key?('Authorization')
    refute catalog_call[2].key?('X-Request-Timestamp')
    time_call = calls.find { |_m, path, _h, _b| path.split('?', 2).first == '/v1/time' }
    refute_nil time_call
    refute time_call[2].key?('Authorization')
    refute time_call[2].key?('X-Request-Timestamp')
    expected_user_agent = "paymos-ruby/#{Paymos::VERSION}"
    assert(calls.all? { |_method, _path, headers, _body| headers['User-Agent'] == expected_user_agent })
    assert_equal 'a%2Fb', Paymos::Signing.path_segment('a/b')
  end

  def test_retry_and_typed_error_contract
    responses = [
      Paymos::Response.new(status: 429, body: '{"detail":"slow down"}', headers: { 'Retry-After' => '0' }),
      Paymos::Response.new(status: 200, body: invoice_json, headers: {})
    ]
    sleeps = []
    sleeper = ->(delay) { sleeps << delay }
    transport = ->(*_args) { responses.shift }
    client = Paymos::Client.new(
      api_key: 'pk', api_secret: 'sk', base_delay: 0, sleeper:, transport:
    )
    invoice = client.invoices.create(project_id: 'prj_1', amount: '10.00', currency: 'USD',
                                     external_order_id: 'order_1')
    assert_equal 'inv_1', invoice.invoice_id
    assert_equal 1, sleeps.length

    attempts = 0
    unavailable = lambda do |*_args|
      attempts += 1
      Paymos::Response.new(status: 503, body: '{"detail":"retry later"}', headers: {})
    end
    client = Paymos::Client.new(api_key: 'pk', api_secret: 'sk', transport: unavailable)
    error = assert_raises(Paymos::UnavailableError) do
      client.invoices.create(project_id: 'prj_1', amount: '10.00', currency: 'USD', external_order_id: 'order_1')
    end
    assert_equal 'unavailable', error.class.name.split('::').last.delete_suffix('Error').downcase
    assert_equal 1, attempts
  end

  def test_repeated_cursor_is_rejected
    responses = [
      Paymos::Response.new(
        status: 200,
        body: JSON.generate(items: [invoice_list_item(invoice_id: 'one')], next_cursor: 'same'),
        headers: {}
      ),
      Paymos::Response.new(status: 200, body: '{"items":[],"next_cursor":"same"}', headers: {})
    ]
    client = Paymos::Client.new(
      api_key: 'pk', api_secret: 'sk', max_retries: 0, transport: ->(*_args) { responses.shift }
    )
    iterator = client.invoices.each(max_pages: 3)
    assert_equal 'one', iterator.next.invoice_id
    assert_raises(Paymos::Error) { iterator.next }
  end

  # A cycle A -> B -> A has no two equal cursors in a row; the walk must still stop at the
  # first cursor it already used instead of reading page B again.
  def test_rejects_previously_seen_nonadjacent_cursor
    requested = []
    pages = [
      { items: [invoice_list_item(invoice_id: 'one')], next_cursor: 'cur_a' },
      { items: [invoice_list_item(invoice_id: 'two')], next_cursor: 'cur_b' },
      { items: [invoice_list_item(invoice_id: 'three')], next_cursor: 'cur_a' },
      { items: [invoice_list_item(invoice_id: 'four')], next_cursor: 'cur_c' }
    ]
    transport = lambda do |_method, url, *_rest|
      requested << url
      Paymos::Response.new(status: 200, body: JSON.generate(pages.shift), headers: {})
    end
    client = Paymos::Client.new(api_key: 'pk', api_secret: 'sk', max_retries: 0, transport:)

    seen = []
    assert_raises(Paymos::Error) { client.invoices.each(max_pages: 10) { |item| seen << item.invoice_id } }
    assert_equal %w[one two three], seen
    assert_equal 3, requested.length
  end

  private

  def invoice_json(invoice_id: 'inv_1')
    JSON.generate(
      invoice_id:, project_id: 'prj_1', status: 'awaiting_payment', is_final: false, is_test: true,
      payment_url: "https://pay.paymos.io/i/#{invoice_id}",
      order: { external_id: 'order_1', amount: '10.00', currency: 'USD' },
      created_at: 1_700_000_000, updated_at: 1_700_000_000
    )
  end

  def invoice_list_item(invoice_id: 'inv_1')
    {
      invoice_id:, project_id: 'prj_1', external_order_id: 'order_1', status: 'awaiting_payment',
      is_final: false, is_test: true, amount: '10.00', currency: 'USD', created_at: 1_700_000_000
    }
  end
end

class WebhookConformanceTest < Minitest::Test
  CONTRACT = SignatureConformanceTest::CONTRACT

  def test_webhook_vector
    vector = CONTRACT.dig('vectors', 'webhook')
    verifier = Paymos::WebhookVerifier.new(vector['secret'], tolerance: vector['tolerance_seconds'])
    assert verifier.verify(vector['header'], vector['raw_body'], now: vector['now'])
    event = verifier.construct_event(vector['header'], vector['raw_body'], now: vector['now'])
    assert_equal 'evt_123', event.event_id
    assert_equal 'inv_123', event.data['invoice_id']
    refute verifier.verify(vector['header'], '{}', now: vector['now'])
    refute verifier.verify("#{vector['header']},t=#{vector['timestamp']}", vector['raw_body'], now: vector['now'])
  end

  def test_signed_ton_webhook_versions_preserve_fields
    fixtures = CONTRACT.dig('vectors', 'ton_webhooks')
    vectors = fixtures.fetch('vectors')
    assert_equal 16, vectors.length
    assert_equal 16, vectors.map { |vector| vector.fetch('name') }.uniq.length
    assert_equal [1, 2], vectors.map { |vector| vector.fetch('version') }.uniq.sort
    expected_versions = {
      'invoice_raw' => 1, 'withdrawal_raw' => 1, 'refund_raw' => 1, 'channel_deposit_raw' => 1,
      'invoice_friendly' => 1, 'withdrawal_friendly' => 1, 'refund_friendly' => 1, 'channel_deposit_friendly' => 1,
      'invoice_v1' => 1, 'withdrawal_v1' => 1, 'refund_v1' => 1, 'channel_deposit_v1' => 1,
      'invoice_v2' => 2, 'withdrawal_v2' => 2, 'refund_v2' => 2, 'channel_deposit_v2' => 2
    }
    assert_equal(expected_versions, vectors.to_h { |vector| [vector.fetch('name'), vector.fetch('version')] })
    verifier = Paymos::WebhookVerifier.new(fixtures.fetch('secret'))
    fixtures.fetch('vectors').each do |vector|
      assert verifier.verify(vector.fetch('header'), vector.fetch('raw_body'), now: fixtures.fetch('now')),
             vector.fetch('name')
      event = verifier.construct_event(vector.fetch('header'), vector.fetch('raw_body'), now: fixtures.fetch('now'))
      assert_equal vector.fetch('event_id'), event.event_id
      assert_equal vector.fetch('event_type'), event.event_type
      assert_equal vector.fetch('version'), event.version
      assert_equal fixtures.fetch('now'), event.occurred_at
      vector.fetch('expect').each do |expected|
        value = expected.fetch('path').reduce(event.data) { |current, key| current.fetch(key) }
        assert_equal expected.fetch('value'), value, vector.fetch('name')
      end
      refute verifier.verify(vector.fetch('header'), "#{vector.fetch('raw_body')} ", now: fixtures.fetch('now'))
    end
  end
end

class RefundConformanceTest < Minitest::Test
  include RefundConformanceFixtures

  def test_refund_simulator_preserves_both_call_forms_and_rejects_ambiguous_status
    calls = []
    body = JSON.parse(withdrawal_json).merge('invoice_id' => 'inv_1', 'mode' => 'full',
                                             'first_sender' => 'address')
    transport = lambda do |method, url, _headers, payload, _timeout|
      calls << [method, URI(url).request_uri, JSON.parse(payload)]
      Paymos::Response.new(status: 200, body: JSON.generate(body), headers: {})
    end
    client = Paymos::Client.new(api_key: 'pk', api_secret: 'sk', transport: transport)

    %w[completed failed cancelled].each do |status|
      assert_equal 'inv_1', client.refunds.simulate('wdr /?', status).invoice_id
      assert_equal 'inv_1', client.refunds.simulate('wdr /?', status: status).invoice_id
    end
    assert_equal 6, calls.length
    assert_equal(%w[completed completed failed failed cancelled cancelled], calls.map do |call|
      call[2].fetch('status')
    end)
    assert(calls.all? do |method, path, _payload|
      method == 'POST' && path == '/v1/sandbox/refunds/wdr%20%2F%3F/simulate'
    end)

    assert_raises(ArgumentError) { client.refunds.simulate('id') }
    assert_raises(ArgumentError) { client.refunds.simulate('id', 'completed', status: 'failed') }
    assert_raises(ArgumentError) { client.refunds.simulate('id', nil, status: 'completed') }
    [nil, '', 'created', 'COMPLETED'].each do |status|
      assert_raises(ArgumentError) { client.refunds.simulate('id', status) }
      assert_raises(ArgumentError) { client.refunds.simulate('id', status: status) }
    end
    assert_equal 6, calls.length
  end

  def test_refund_model_preserves_optional_wire_fields_and_legacy_responses
    body = JSON.parse(withdrawal_json).merge('invoice_id' => 'inv_1', 'mode' => 'full',
                                             'first_sender' => 'address')
    legacy = Paymos::Refund.from(body)
    assert_nil legacy.type
    assert_nil legacy.project_id
    current = Paymos::Refund.from(body.merge('type' => 'refund', 'project_id' => 'prj_1'))
    assert_equal 'refund', current.type
    assert_equal 'prj_1', current.project_id
    assert_equal 'address', current.destination_address
  end
end

class InvoiceProductsWireConformanceTest < Minitest::Test
  CONTRACT = SignatureConformanceTest::CONTRACT

  def test_invoice_products_transport_conformance_and_legacy_deserialization
    vectors = CONTRACT.fetch('vectors').fetch('invoices')
    responses = [
      vectors.fetch('create_single_product').fetch('response'),
      vectors.fetch('create_multi_product').fetch('response'),
      vectors.fetch('create_multi_product').fetch('response'),
      vectors.fetch('legacy_without_products').fetch('response'),
      vectors.fetch('null_products').fetch('response')
    ]
    captured_bodies = []
    transport = lambda do |_method, _url, _headers, body, _timeout|
      captured_bodies << (body ? JSON.parse(body) : nil)
      Paymos::Response.new(status: 200, body: JSON.generate(responses.shift), headers: {})
    end
    client = Paymos::Client.new(api_key: 'pk', api_secret: 'sk', transport:, max_retries: 0)

    single_product = Paymos::InvoiceProduct.new(
      title: 'Studio Pro',
      description: 'One-month access',
      quantity: 2,
      unit_amount: '24.50'
    )
    single_body = vectors.fetch('create_single_product').fetch('body')
    single_invoice = client.invoices.create(
      project_id: single_body.fetch('project_id'),
      amount: single_body.fetch('amount'),
      currency: single_body.fetch('currency'),
      external_order_id: single_body.fetch('external_order_id'),
      products: [single_product]
    )
    assert_equal single_body, captured_bodies[0]
    assert_equal %w[description quantity title unit_amount], captured_bodies[0].fetch('products')[0].keys.sort
    refute captured_bodies[0].fetch('products')[0].key?('image_url')
    assert_equal 1, single_invoice.order.products.length
    assert_instance_of Paymos::InvoiceProduct, single_invoice.order.products[0]
    assert_equal single_product.to_h, single_invoice.order.products[0].to_h

    multi_body = vectors.fetch('create_multi_product').fetch('body')
    multi_invoice = client.invoices.create(
      project_id: multi_body.fetch('project_id'),
      amount: multi_body.fetch('amount'),
      currency: multi_body.fetch('currency'),
      external_order_id: multi_body.fetch('external_order_id'),
      products: [
        single_product,
        Paymos::InvoiceProduct.new(title: 'Priority Support', quantity: 1, unit_amount: '12.00')
      ]
    )
    assert_equal multi_body, captured_bodies[1]
    assert_equal %w[quantity title unit_amount], captured_bodies[1].fetch('products')[1].keys.sort
    assert_equal 2, multi_invoice.order.products.length
    assert_nil multi_invoice.order.products[1].description
    assert_equal '12.00', multi_invoice.order.products[1].unit_amount

    client.invoices.create(
      project_id: multi_body.fetch('project_id'),
      amount: multi_body.fetch('amount'),
      currency: multi_body.fetch('currency'),
      external_order_id: multi_body.fetch('external_order_id'),
      products: [
        single_product,
        { title: 'Priority Support', description: nil, quantity: 1, unit_amount: '12.00' }
      ]
    )
    assert_equal multi_body, captured_bodies[2]
    assert_equal %w[quantity title unit_amount], captured_bodies[2].fetch('products')[1].keys.sort

    legacy_body = vectors.fetch('legacy_without_products').fetch('body')
    legacy_invoice = client.invoices.create(
      project_id: legacy_body.fetch('project_id'),
      amount: legacy_body.fetch('amount'),
      currency: legacy_body.fetch('currency'),
      external_order_id: legacy_body.fetch('external_order_id')
    )
    assert_equal legacy_body, captured_bodies[3]
    refute captured_bodies[3].key?('products')
    assert_nil legacy_invoice.order.products

    null_body = vectors.fetch('null_products').fetch('body')
    null_invoice = client.invoices.create(
      project_id: null_body.fetch('project_id'),
      amount: null_body.fetch('amount'),
      currency: null_body.fetch('currency'),
      external_order_id: null_body.fetch('external_order_id'),
      products: nil
    )
    refute captured_bodies[4].key?('products')
    assert_nil null_invoice.order.products
  end

  def test_invoice_products_strips_retired_image_keys_without_mutating_caller_hashes
    vectors = CONTRACT.fetch('vectors').fetch('invoices')
    captured = []
    transport = lambda do |_method, _url, _headers, body, _timeout|
      captured << JSON.parse(body)
      Paymos::Response.new(status: 200, body: JSON.generate(vectors.fetch('create_multi_product').fetch('response')),
                           headers: {})
    end
    client = Paymos::Client.new(api_key: 'pk', api_secret: 'sk', transport:, max_retries: 0)

    product_a = {
      'title' => 'Studio Pro',
      'description' => 'One-month access',
      'quantity' => 2,
      'unit_amount' => '24.50',
      'image_url' => 'https://cdn.example/retired.png',
      'sku' => 'SKU-001'
    }
    product_b = {
      title: 'Priority Support',
      description: nil,
      quantity: 1,
      unit_amount: '12.00',
      image_url: nil,
      imageUrl: 'https://cdn.example/retired-camel.png',
      custom_tag: 'keep-me'
    }
    snapshot_a = JSON.generate(product_a)
    snapshot_b = JSON.generate(product_b)

    client.invoices.create(
      project_id: 'prj_1',
      amount: '59.00',
      currency: 'USD',
      external_order_id: 'order-legacy-image-strip',
      products: [product_a, product_b]
    )

    sent_products = captured[0].fetch('products')
    assert_equal(
      [
        {
          'title' => 'Studio Pro',
          'description' => 'One-month access',
          'quantity' => 2,
          'unit_amount' => '24.50',
          'sku' => 'SKU-001'
        },
        {
          'title' => 'Priority Support',
          'quantity' => 1,
          'unit_amount' => '12.00',
          'custom_tag' => 'keep-me'
        }
      ],
      sent_products
    )
    sent_products.each do |item|
      refute item.key?('image_url')
      refute item.key?('imageUrl')
    end
    assert_equal snapshot_a, JSON.generate(product_a)
    assert_equal snapshot_b, JSON.generate(product_b)
  end
end

class InvoiceProductModelConformanceTest < Minitest::Test
  CONTRACT = SignatureConformanceTest::CONTRACT
  RBS = File.read(File.expand_path('../sig/paymos.rbs', __dir__))

  def test_invoice_product_to_h_omits_nil_optional_keys
    assert_equal %i[title description quantity unit_amount], Paymos::InvoiceProduct.field_names
    minimal = Paymos::InvoiceProduct.new(title: 'Priority Support', quantity: 1, unit_amount: '12.00')
    assert_equal({ title: 'Priority Support', quantity: 1, unit_amount: '12.00' }, minimal.to_h)
    assert_nil minimal.description

    explicit_nil = Paymos::InvoiceProduct.new(
      title: 'Priority Support', description: nil, quantity: 1, unit_amount: '12.00'
    )
    assert_equal({ title: 'Priority Support', quantity: 1, unit_amount: '12.00' }, explicit_nil.to_h)

    full = Paymos::InvoiceProduct.new(
      title: 'Studio Pro',
      description: 'One-month access',
      quantity: 2,
      unit_amount: '24.50'
    )
    assert_equal(
      {
        title: 'Studio Pro',
        description: 'One-month access',
        quantity: 2,
        unit_amount: '24.50'
      },
      full.to_h
    )
  end

  def test_invoice_product_legacy_image_url_compatibility_omitted_from_wire
    with_nil = Paymos::InvoiceProduct.new(
      title: 'Priority Support',
      description: nil,
      image_url: nil,
      quantity: 1,
      unit_amount: '12.00'
    )
    assert_nil with_nil.image_url
    assert_nil with_nil[:image_url]
    assert_equal({ title: 'Priority Support', quantity: 1, unit_amount: '12.00' }, with_nil.to_h)
    refute with_nil.to_h.key?(:image_url)

    with_url = Paymos::InvoiceProduct.new(
      title: 'Studio Pro',
      description: 'One-month access',
      image_url: 'https://cdn.example/retired.png',
      quantity: 2,
      unit_amount: '24.50'
    )
    assert_equal 'https://cdn.example/retired.png', with_url.image_url
    assert_equal 'https://cdn.example/retired.png', with_url[:image_url]
    assert_equal(
      { title: 'Studio Pro', description: 'One-month access', quantity: 2, unit_amount: '24.50' },
      with_url.to_h
    )
    refute with_url.to_h.key?(:image_url)

    assert_raises(ArgumentError) do
      Paymos::InvoiceProduct.new(title: 'Bad', quantity: 1, unit_amount: '1.00', unexpected: 'nope')
    end

    legacy_response = Paymos::InvoiceProduct.from(
      'title' => 'Studio Pro',
      'description' => 'One-month access',
      'image_url' => 'https://cdn.example/historical.png',
      'quantity' => 2,
      'unit_amount' => '24.50'
    )
    assert_equal 'https://cdn.example/historical.png', legacy_response.image_url
    refute legacy_response.to_h.key?(:image_url)

    null_image_response = Paymos::InvoiceProduct.from(
      'title' => 'Priority Support',
      'image_url' => nil,
      'quantity' => 1,
      'unit_amount' => '12.00'
    )
    assert_nil null_image_response.image_url

    vectors = CONTRACT.fetch('vectors').fetch('invoices')
    single_fixture = vectors.fetch('create_single_product')
    captured_body = nil
    transport = lambda do |_method, _url, _headers, body, _timeout|
      captured_body = JSON.parse(body)
      Paymos::Response.new(status: 200, body: JSON.generate(single_fixture.fetch('response')), headers: {})
    end
    client = Paymos::Client.new(api_key: 'pk', api_secret: 'sk', transport:, max_retries: 0)
    body_fixture = single_fixture.fetch('body')
    client.invoices.create(
      project_id: body_fixture.fetch('project_id'),
      amount: body_fixture.fetch('amount'),
      currency: body_fixture.fetch('currency'),
      external_order_id: body_fixture.fetch('external_order_id'),
      products: [with_url]
    )
    assert_equal body_fixture, captured_body
    refute captured_body.fetch('products')[0].key?('image_url')
  end

  def test_order_from_rejects_non_array_products
    assert_raises(Paymos::Error) do
      Paymos::Order.from(
        'external_id' => 'order_1',
        'amount' => '10.00',
        'currency' => 'USD',
        'products' => 'not-an-array'
      )
    end
  end

  def test_rbs_declares_invoice_product_order_products_and_create_keyword
    product_block = RBS.match(/^  class InvoiceProduct < Model\n(.*?)^  end$/m)&.[](1)
    refute_nil product_block
    assert_includes product_block, 'attr_reader title: String'
    assert_includes product_block, 'attr_reader description: String?'
    assert_includes product_block, 'attr_reader image_url: String?'
    assert_includes product_block, 'attr_reader quantity: Integer'
    assert_includes product_block, 'attr_reader unit_amount: String'
    assert_includes product_block, '?description: String?'
    assert_includes product_block, '?image_url: String?'

    order_block = RBS.match(/^  class Order < Model\n(.*?)^  end$/m)&.[](1)
    refute_nil order_block
    assert_includes order_block, 'attr_reader products: Array[InvoiceProduct]?'

    invoices_block = RBS.match(/^  class Invoices\n(.*?)^  end$/m)&.[](1)
    refute_nil invoices_block
    assert_match(/def create:.*?\?products: Array\[InvoiceProduct/, invoices_block)
  end
end
