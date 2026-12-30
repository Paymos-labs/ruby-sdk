# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'minitest/autorun'
require 'openssl'
require 'uri'
require_relative '../lib/paymos'

module DiscoveryPayoutFixtures
  CONTRACT = JSON.parse(File.read(File.expand_path('../conformance/contract.json', __dir__)))
  VECTORS = CONTRACT.fetch('vectors')
  RBS = File.read(File.expand_path('../sig/paymos.rbs', __dir__))

  private

  def stub_client(*responses)
    @calls = []
    transport = lambda do |method, url, headers, body, _timeout|
      @calls << [method, URI(url).request_uri, headers, body]
      response = responses.shift
      raise 'Unexpected HTTP request' if response.nil?

      status, response_body = response
      Paymos::Response.new(status:, body: JSON.generate(response_body), headers: {})
    end
    Paymos::Client.new(
      api_key: 'pk_test_key',
      api_secret: 'sk_test_secret',
      transport:,
      clock: -> { 1_700_000_000 },
      max_retries: 0,
      base_delay: 0
    )
  end

  def assert_signed(call)
    method, request_uri, headers, body = call
    path, query = request_uri.split('?', 2)
    timestamp = headers.fetch('X-Request-Timestamp')
    hash = body.nil? ? '' : Digest::SHA256.hexdigest(body)
    canonical = [timestamp, method, path, query ? "?#{query}" : '', hash].join("\n")
    signature = Base64.strict_encode64(OpenSSL::HMAC.digest('SHA256', 'sk_test_secret', canonical))

    assert_equal '1700000000', timestamp
    assert_equal "HMAC-SHA256 pk_test_key:#{signature}", headers.fetch('Authorization')
    assert_equal "paymos-ruby/#{Paymos::VERSION}", headers.fetch('User-Agent')
  end
end

class DiscoveryEndpointsTest < Minitest::Test
  include DiscoveryPayoutFixtures

  def test_catalog_is_anonymous_and_forward_compatible
    contract_response = VECTORS.dig('catalog', 'get', 'response')
    future_response = {
      'min_invoice_usd' => '1.00',
      'max_invoice_usd' => '1000000.00',
      'fiat_currencies' => %w[USD EUR],
      'items' => [
        {
          'currency' => 'NATIVE',
          'network' => 'FUTURE_L3',
          'chain_id' => 999_999,
          'token_decimals' => 18,
          'withdrawal_amount_precision' => 18,
          'contract_address' => nil,
          'deposit_status' => 'maintenance_v2',
          'withdrawal_status' => 'deprecated_v2',
          'min_deposit' => nil,
          'min_withdrawal' => nil
        }
      ]
    }
    client = stub_client([200, contract_response], [200, future_response])

    catalog = client.catalog.get
    assert_instance_of Paymos::Catalog, catalog
    assert_equal ['GET', '/v1/catalog'], @calls[0].first(2)
    refute @calls[0][2].key?('Authorization')
    refute @calls[0][2].key?('X-Request-Timestamp')
    assert_equal "paymos-ruby/#{Paymos::VERSION}", @calls[0][2]['User-Agent']
    assert_equal '1.00', catalog.min_invoice_usd
    assert_equal '1000000.00', catalog.max_invoice_usd
    assert_equal %w[USD EUR], catalog.fiat_currencies
    item = catalog.items.first
    assert_equal 'USDT', item.currency
    assert_equal 'TRC20', item.network
    assert_equal 728_126_428, item.chain_id
    assert_equal 6, item.token_decimals
    assert_equal 6, item.withdrawal_amount_precision
    assert_equal 'available', item.deposit_status
    assert_equal 'available', item.withdrawal_status
    assert_equal '1', item.min_deposit
    assert_equal '1', item.min_withdrawal

    future = client.catalog.get
    refute @calls[1][2].key?('Authorization')
    assert_equal 'FUTURE_L3', future.items.first.network
    assert_equal 'maintenance_v2', future.items.first.deposit_status
    assert_equal 'deprecated_v2', future.items.first.withdrawal_status
    assert_nil future.items.first.contract_address
    assert_nil future.items.first.min_deposit
    assert_nil future.items.first.min_withdrawal
  end

  def test_rates_signs_sorted_repeatable_filters
    response = VECTORS.dig('rates', 'get', 'response')
    client = stub_client([200, response], [200, response])

    defaults = client.rates.get
    assert_instance_of Paymos::Rates, defaults
    assert_equal ['GET', '/v1/rates'], @calls[0].first(2)
    assert_signed(@calls[0])
    assert_equal 'USDT', defaults.items.first.currency
    assert_equal 'USD', defaults.items.first.fiat
    assert_equal '1', defaults.items.first.rate
    assert_equal 1_766_700_000, defaults.items.first.as_of

    client.rates.get(currency: %w[USDT USDC], fiat: %w[USD EUR])
    assert_equal ['GET', '/v1/rates?currency=USDC&currency=USDT&fiat=EUR&fiat=USD'], @calls[1].first(2)
    assert_signed(@calls[1])
  end

  def test_project_payment_methods_encodes_id_and_decodes_contract
    response = VECTORS.dig('projects', 'payment_methods', 'response')
    future_response = {
      'project_id' => 'prj/1 a',
      'is_test' => true,
      'min_invoice_usd' => '2.00',
      'max_invoice_usd' => '5000.00',
      'max_deposit_usd' => nil,
      'customer_fee_percent' => 50,
      'payment_window_seconds' => 3600,
      'fiat_currencies' => ['USD'],
      'items' => [
        {
          'currency' => 'TON',
          'network' => 'FUTURE_TON_V2',
          'chain_id' => -239,
          'token_decimals' => 9,
          'contract_address' => nil,
          'status' => 'scheduled_pause',
          'min_deposit' => nil
        }
      ]
    }
    client = stub_client([200, response], [200, future_response])

    methods = client.projects.payment_methods('prj_1')
    assert_instance_of Paymos::ProjectPaymentMethods, methods
    assert_equal ['GET', '/v1/projects/prj_1/payment-methods'], @calls[0].first(2)
    assert_signed(@calls[0])
    assert_equal 'prj_1', methods.project_id
    refute methods.is_test
    assert_equal '50000.00', methods.max_deposit_usd
    assert_equal 0, methods.customer_fee_percent
    assert_equal 1800, methods.payment_window_seconds
    assert_equal %w[USD EUR], methods.fiat_currencies
    assert_equal 'TRC20', methods.items.first.network
    assert_equal 'available', methods.items.first.status
    assert_equal '1', methods.items.first.min_deposit

    encoded = client.projects.payment_methods('prj/1 a')
    assert_equal ['GET', '/v1/projects/prj%2F1%20a/payment-methods'], @calls[1].first(2)
    assert_signed(@calls[1])
    assert encoded.is_test
    assert_nil encoded.max_deposit_usd
    assert_equal 'FUTURE_TON_V2', encoded.items.first.network
    assert_equal 'scheduled_pause', encoded.items.first.status
    assert_nil encoded.items.first.contract_address
    assert_nil encoded.items.first.min_deposit

    assert_raises(ArgumentError) { client.projects.payment_methods(' ') }
  end
end

class PayoutOptionsAndEstimateTest < Minitest::Test
  include DiscoveryPayoutFixtures

  def test_withdrawal_options_decodes_available_paused_and_limits
    response = VECTORS.dig('withdrawals', 'options', 'response')
    paused_response = {
      'is_test' => true,
      'items' => [
        {
          'currency' => 'USDT',
          'network' => 'FUTURE_CHAIN',
          'chain_id' => 777_777,
          'token_decimals' => 18,
          'withdrawal_amount_precision' => 6,
          'status' => 'paused_v2'
        }
      ],
      'limits' => {
        'max_amount_usd' => nil,
        'max_active' => nil,
        'free_slots' => nil,
        'whitelist_required' => true
      }
    }
    client = stub_client([200, response], [200, paused_response])

    options = client.withdrawals.options
    assert_instance_of Paymos::WithdrawalOptions, options
    assert_equal ['GET', '/v1/withdrawals/options'], @calls[0].first(2)
    assert_signed(@calls[0])
    refute options.is_test
    item = options.items.first
    assert_equal 'TRC20', item.network
    assert_equal '0.85', item.fee
    assert_equal '1.7', item.cold_destination_fee
    assert_equal '50000.00', options.limits.max_amount_usd
    assert_equal 20, options.limits.max_active
    assert_equal 19, options.limits.free_slots
    refute options.limits.whitelist_required

    paused = client.withdrawals.options
    assert paused.is_test
    assert_equal 'FUTURE_CHAIN', paused.items.first.network
    assert_equal 'paused_v2', paused.items.first.status
    assert_nil paused.items.first.min_amount
    assert_nil paused.items.first.fee
    assert_nil paused.items.first.cold_destination_fee
    assert_nil paused.limits.max_amount_usd
    assert_nil paused.limits.max_active
    assert_nil paused.limits.free_slots
    assert paused.limits.whitelist_required
  end

  def test_withdrawal_estimate_serializes_optional_fields_and_blockers
    estimate_vector = VECTORS.dig('withdrawals', 'estimate')
    blocked_response = {
      'currency' => 'USDT',
      'network' => 'FUTURE_NET',
      'token_decimals' => 18,
      'withdrawal_amount_precision' => 6,
      'min_amount' => '0.000001',
      'fee' => '0.5',
      'cold_destination_fee' => nil,
      'destination_state' => 'future_probe_state',
      'priced_blind' => true,
      'binding' => false,
      'estimated_at' => 1_766_700_001,
      'amount' => nil,
      'recipient_amount' => nil,
      'total_debit' => nil,
      'available_balance' => '10.000001',
      'sufficient_balance' => nil,
      'blockers' => %w[whitelist_required future_policy_blocker]
    }
    client = stub_client([200, estimate_vector.fetch('response')], [200, blocked_response])

    full = client.withdrawals.estimate(
      currency: 'USDT',
      network: 'TRC20',
      destination_address: 'TF5sU8ARfUXFwxrdHoQbnU8iEtmkuG8Mpk',
      amount: '10'
    )
    assert_equal ['POST', '/v1/withdrawals/estimate'], @calls[0].first(2)
    assert_signed(@calls[0])
    assert_equal estimate_vector.fetch('body'), JSON.parse(@calls[0][3])
    assert_equal '1.7', full.fee
    assert_equal 'cold', full.destination_state
    refute full.priced_blind
    refute full.binding
    assert_equal '11.7', full.total_debit
    assert_equal true, full.sufficient_balance
    assert_equal [], full.blockers

    minimal = client.withdrawals.estimate(currency: 'USDT', network: 'FUTURE_NET')
    sent_minimal = JSON.parse(@calls[1][3])
    assert_equal({ 'currency' => 'USDT', 'network' => 'FUTURE_NET' }, sent_minimal)
    assert_equal 'future_probe_state', minimal.destination_state
    assert minimal.priced_blind
    assert_nil minimal.amount
    assert_nil minimal.recipient_amount
    assert_nil minimal.total_debit
    assert_nil minimal.sufficient_balance
    assert_equal %w[whitelist_required future_policy_blocker], minimal.blockers

    assert_raises(ArgumentError) { client.withdrawals.estimate(currency: ' ', network: 'TRC20') }
    assert_raises(ArgumentError) { client.withdrawals.estimate(currency: 'USDT', network: 'TRC20', amount: ' ') }
  end
end

class PayoutCreateAndErrorsTest < Minitest::Test
  include DiscoveryPayoutFixtures

  def test_create_withdrawal_max_fee_and_list_chain_fields
    controls_body = VECTORS.dig('withdrawals', 'create_controls', 'body')
    withdrawal_payload = {
      'withdrawal_id' => 'wdr_1',
      'external_order_id' => 'payout-order-1',
      'status' => 'created',
      'is_final' => false,
      'is_test' => true,
      'amount' => '10',
      'fee' => '0.85',
      'currency' => 'USDT',
      'network' => 'TRC20',
      'destination_address' => 'TLa2f6VPqDgRE67v1736s7bJ8Ray5wYjU7',
      'created_at' => 1_700_000_000
    }
    list_payload = {
      'items' => [
        withdrawal_payload.merge(
          'withdrawal_id' => 'wdr_done',
          'status' => 'completed',
          'is_final' => true,
          'tx_hash' => '0xabc123',
          'explorer_url' => 'https://tronscan.org/#/transaction/0xabc123'
        ),
        withdrawal_payload.merge('withdrawal_id' => 'wdr_pending')
      ],
      'next_cursor' => nil
    }
    client = stub_client([201, withdrawal_payload], [201, withdrawal_payload], [200, list_payload])

    client.withdrawals.create(
      destination_address: 'TLa2f6VPqDgRE67v1736s7bJ8Ray5wYjU7',
      network: 'TRC20',
      currency: 'USDT',
      amount: '10',
      external_order_id: 'payout-order-1',
      max_fee: '1.00'
    )
    assert_equal controls_body, JSON.parse(@calls[0][3])

    client.withdrawals.create(
      destination_address: 'TLa2f6VPqDgRE67v1736s7bJ8Ray5wYjU7',
      network: 'TRC20',
      currency: 'USDT',
      amount: '10',
      external_order_id: 'payout-order-2'
    )
    refute JSON.parse(@calls[1][3]).key?('max_fee')

    page = client.withdrawals.list
    assert_equal '0xabc123', page.items[0].tx_hash
    assert_equal 'https://tronscan.org/#/transaction/0xabc123', page.items[0].explorer_url
    assert_nil page.items[1].tx_hash
    assert_nil page.items[1].explorer_url

    assert_raises(ArgumentError) do
      client.withdrawals.create(
        destination_address: 'TLa', network: 'TRC20', currency: 'USDT',
        amount: '10', external_order_id: 'ord_1', max_fee: ' '
      )
    end
  end

  def test_problem_details_extensions_and_rbs_declarations
    problems = VECTORS.fetch('problem_details')
    fee_error = Paymos.api_error(409, JSON.generate(problems.fetch('withdrawal_fee_exceeded')))
    assert_instance_of Paymos::ConflictError, fee_error
    assert_equal 'withdrawal_fee_exceeded', fee_error.code
    assert_equal '1.7', fee_error.actual_fee
    assert_equal '1.0', fee_error.max_fee
    assert_nil fee_error.existing_withdrawal_id
    assert_equal [], fee_error.conflicting_fields

    conflict_error = Paymos.api_error(409, JSON.generate(problems.fetch('withdrawal_idempotency_conflict')))
    assert_instance_of Paymos::ConflictError, conflict_error
    assert_equal 'withdrawal_idempotency_conflict', conflict_error.code
    assert_equal 'wdr_74BPZFhr9qy9Uz2fbRkdJX', conflict_error.existing_withdrawal_id
    assert_equal %w[amount network], conflict_error.conflicting_fields
    assert_nil conflict_error.actual_fee
    assert_nil conflict_error.max_fee

    malformed = Paymos.api_error(409, JSON.generate(problems.fetch('withdrawal_fee_exceeded').merge('status' => 400)))
    assert_equal '', malformed.code
    assert_nil malformed.actual_fee
    assert_nil malformed.max_fee
    assert_nil malformed.existing_withdrawal_id
    assert_equal [], malformed.conflicting_fields

    %w[Catalog Rates ProjectPaymentMethods WithdrawalOptions WithdrawalEstimate].each do |name|
      assert_includes RBS, "class #{name} < Model"
    end
    assert_includes RBS, 'def actual_fee: () -> String?'
    assert_includes RBS, 'def conflicting_fields: () -> Array[String]'
    refute_includes RBS, 'def conflicting_fields: () -> Array[String]?'
    assert_includes RBS, '?max_fee: String?'
  end

  def test_base_url_origin_validation_parity
    valid_urls = [
      'https://api.paymos.io',
      'https://api.paymos.io/',
      'https://sandbox.paymos.io:8443/',
      'http://localhost:8080',
      'http://localhost:8080/',
      'http://127.0.0.1:8080',
      'http://127.0.0.1:8080/',
      'http://[::1]:8080',
      'http://[::1]:8080/'
    ]
    valid_urls.each do |url|
      client = Paymos::Client.new(api_key: 'pk_test_key', api_secret: 'sk_test_secret', base_url: url)
      assert_instance_of Paymos::Client, client
    end

    invalid_urls = [
      '',
      '   ',
      'http://api.paymos.io',
      'http://example.com:8080',
      'ftp://api.paymos.io',
      'https://',
      'https://:443',
      'https://api.paymos.io:',
      'https:api.paymos.io',
      'https://api.paymos.io/v1',
      'https://api.paymos.io/proxy',
      'https://api.paymos.io//',
      'https://api.paymos.io///',
      'http://127.0.0.1:8080/v1',
      'http://127.0.0.1:8080///',
      'https://api.paymos.io/.',
      'https://api.paymos.io/a/..',
      'https://api.paymos.io?foo=bar',
      'https://api.paymos.io/?foo=bar',
      'https://api.paymos.io?',
      'https://api.paymos.io#frag',
      'https://api.paymos.io/#frag',
      'https://api.paymos.io#',
      'https://user:pass@api.paymos.io',
      'https://user@api.paymos.io',
      'https://:pass@api.paymos.io',
      'https://@api.paymos.io',
      'http://user:pass@127.0.0.1:8080',
      'https://%6c%6f%63%61%6c%68%6f%73%74',
      'http://%6c%6f%63%61%6c%68%6f%73%74:8080',
      'https://api.paymos.io%2e',
      'http://[::1%25eth0]:8080',
      'https://api.paymos.io\\v1',
      "https://api.paymos.io\r\n"
    ]
    invalid_urls.each do |url|
      assert_raises(Paymos::ConfigurationError, "Expected rejection for #{url.inspect}") do
        Paymos::Client.new(api_key: 'pk_test_key', api_secret: 'sk_test_secret', base_url: url)
      end
    end
  end
end
