# frozen_string_literal: true

require 'json'
require 'net/http'
require 'time'
require 'timeout'
require 'uri'

module Paymos
  Response = Struct.new(:status, :body, :headers, keyword_init: true) do
    def initialize(status:, body:, headers: {})
      super(status: Integer(status), body: String(body), headers: headers.to_h.transform_values do |value|
        String(value)
      end.freeze)
      freeze
    end
  end

  class Client
    SAFE_METHODS = %w[GET HEAD OPTIONS].freeze

    attr_reader :catalog, :rates, :projects, :invoices, :withdrawals, :refunds, :balances, :system,
                :payment_channels, :payment_channel_deposits

    def initialize(api_key:, api_secret:, base_url: 'https://api.paymos.io', timeout: 30,
                   max_retries: 2, base_delay: 0.150, transport: nil,
                   clock: -> { Time.now.to_i }, sleeper: ->(seconds) { sleep(seconds) }, random: Random.new)
      raise ConfigurationError, 'api_key and api_secret are required' if api_key.to_s.empty? || api_secret.to_s.empty?
      unless timeout.positive? && max_retries >= 0 && base_delay >= 0
        raise ConfigurationError,
              'timeout, max_retries, and base_delay are invalid'
      end
      validate_base_url(base_url)

      @api_key = api_key
      @api_secret = api_secret
      @base_url = base_url.delete_suffix('/')
      @timeout = timeout
      @max_retries = max_retries
      @base_delay = base_delay
      @transport = transport || method(:default_transport)
      @clock = clock
      @sleeper = sleeper
      @random = random
      @catalog = CatalogResource.new(self)
      @rates = RatesResource.new(self)
      @projects = Projects.new(self)
      @invoices = Invoices.new(self)
      @withdrawals = Withdrawals.new(self)
      @refunds = Refunds.new(self)
      @payment_channels = PaymentChannels.new(self)
      @payment_channel_deposits = PaymentChannelDeposits.new(self)
      @balances = Balances.new(self)
      @system = System.new(self)
    end

    def request(method, path, payload: nil, query: '', authenticated: true)
      method = method.to_s.upcase
      body = payload.nil? ? '' : JSON.generate(payload)
      attempts = 0

      loop do
        begin
          headers = request_headers(method, path, query, body, authenticated:)
          response = @transport.call(method, "#{@base_url}#{path}#{query}", headers, body.empty? ? nil : body, @timeout)
        rescue IOError, SystemCallError, Timeout::Error, SocketError => e
          if attempts < @max_retries && SAFE_METHODS.include?(method)
            wait(attempts, nil)
            attempts += 1
            next
          end
          raise Error, "Paymos request failed: #{e.message}", cause: e
        end

        unless response.respond_to?(:status) && response.respond_to?(:body) && response.respond_to?(:headers)
          raise Error, 'Paymos transport returned an invalid response'
        end

        if attempts < @max_retries && retryable?(method, response.status)
          wait(attempts, header(response.headers, 'retry-after'))
          attempts += 1
          next
        end

        unless (200..299).cover?(response.status)
          raise Paymos.api_error(response.status, response.body,
                                 response.headers)
        end
        raise Error, 'Paymos API returned an empty response' if response.body.to_s.empty?

        begin
          return JSON.parse(response.body)
        rescue JSON::ParserError => e
          raise Error, "Paymos API returned invalid JSON: #{e.message}"
        end
      end
    end

    private

    def request_headers(method, path, query, body, authenticated:)
      headers = {
        'Accept' => 'application/json',
        'User-Agent' => "paymos-ruby/#{VERSION}"
      }
      return headers unless authenticated

      timestamp = @clock.call.to_i.to_s
      headers.merge(
        'Authorization' => Signing.authorization(@api_key, @api_secret, timestamp, method, path, query, body),
        'X-Request-Timestamp' => timestamp,
        'Content-Type' => 'application/json'
      )
    end

    # The API secret signs every request, so the scheme decides whether that credential is
    # readable in transit. HTTPS in production; plain HTTP only against a loopback host, which
    # is what a local integration test points at. Mirrors the Rust SDK's validate_base_url.
    def validate_base_url(base_url)
      raise ConfigurationError, 'base_url is required' unless base_url.is_a?(String) && !base_url.strip.empty?

      if base_url.match?(/[\x00-\x20\x7f%?#@\\]/) || !base_url.match?(%r{\Ahttps?://}i)
        raise ConfigurationError, 'base_url must be an absolute origin without a path'
      end

      origin = URI.parse(base_url)
      unless valid_base_origin?(base_url, origin)
        raise ConfigurationError, 'base_url must be an absolute origin without a path'
      end

      scheme = origin.scheme.to_s.downcase
      loopback = %w[localhost 127.0.0.1 ::1 [::1]].include?(origin.host.to_s.downcase)
      return if scheme == 'https' || (scheme == 'http' && loopback)

      raise ConfigurationError, 'base_url must use HTTPS (HTTP is allowed only for loopback tests)'
    rescue URI::InvalidURIError => e
      raise ConfigurationError, "base_url is invalid: #{e.message}"
    end

    def valid_base_origin?(base_url, origin)
      origin.absolute? &&
        !origin.host.to_s.empty? &&
        origin.userinfo.nil? &&
        [nil, '', '/'].include?(origin.path) &&
        origin.query.nil? &&
        origin.fragment.nil? &&
        (origin.port.nil? || origin.port.between?(1, 65_535)) &&
        !base_url.delete_suffix('/').end_with?(':')
    end

    def default_transport(method, url, headers, body, timeout)
      uri = URI(url)
      request_type = Net::HTTP.const_get(method.capitalize)
      request = request_type.new(uri)
      headers.each { |key, value| request[key] = value }
      request.body = body unless body.nil?
      response = Net::HTTP.start(
        uri.host,
        uri.port,
        use_ssl: uri.scheme == 'https',
        open_timeout: timeout,
        read_timeout: timeout
      ) { |http| http.request(request) }
      Response.new(status: response.code.to_i, body: response.body.to_s,
                   headers: response.to_hash.transform_values(&:first))
    end

    def retryable?(method, status)
      status == 429 || (status >= 500 && SAFE_METHODS.include?(method))
    end

    def wait(attempt, retry_after)
      delay = (@base_delay * (2**attempt)) + (@random.rand * @base_delay)
      parsed_retry_after = retry_after_seconds(retry_after)
      delay = [delay, parsed_retry_after].max unless parsed_retry_after.nil?
      @sleeper.call(delay)
    end

    def retry_after_seconds(value)
      return nil if value.to_s.empty?
      return value.to_i if value.to_s.match?(/\A\d+\z/)

      [Time.httpdate(value.to_s).to_i - @clock.call.to_i, 0].max
    rescue ArgumentError
      nil
    end

    def header(headers, name)
      pair = headers.to_h.find { |key, _value| key.to_s.casecmp?(name) }
      pair&.last
    end
  end

  class Resource
    def initialize(client)
      @client = client
    end

    private

    def segment(value)
      raise ArgumentError, 'Resource ID is required' unless value.is_a?(String) && !value.strip.empty?
      raise ArgumentError, 'Resource ID must not be a dot path segment' if %w[. ..].include?(value.strip)

      Signing.path_segment(value)
    end

    def validate_reason(reason)
      unless reason.is_a?(String) && reason.length.between?(1, 500) && !reason.strip.empty?
        raise ArgumentError, 'Cancellation reason must contain 1 to 500 characters'
      end

      reason
    end

    def validate_list_filters(filters)
      limit = filters[:limit]
      unless limit.nil? || (limit.is_a?(Integer) && limit.between?(
        1, 100
      ))
        raise ArgumentError,
              'limit must be between 1 and 100'
      end
      raise ArgumentError, 'cursor cannot be empty' if filters.key?(:cursor) && filters[:cursor].to_s.empty?

      statuses = filters[:status]
      if statuses.is_a?(Array) && (statuses.empty? || statuses.uniq.length != statuses.length)
        raise ArgumentError, 'status must be non-empty and contain no duplicates'
      end

      from = filters[:created_from]
      to = filters[:created_to]
      unless [from, to].compact.all? { |value| value.is_a?(Integer) && value >= 0 }
        raise ArgumentError, 'created_from and created_to must be non-negative Unix seconds'
      end
      raise ArgumentError, 'created_to must be later than created_from' if from && to && from >= to

      filters
    end
  end

  class Invoices < Resource
    def create(project_id:, amount:, currency:, external_order_id:, network: nil,
               customer_fee_percent: nil, client_id: nil, products: nil)
      required_keywords(project_id:, amount:, currency:, external_order_id:)
      if !customer_fee_percent.nil? && !(customer_fee_percent.is_a?(Integer) && customer_fee_percent.between?(0, 100))
        raise ArgumentError, 'customer_fee_percent must be between 0 and 100'
      end

      payload = { project_id:, amount:, currency:, external_order_id:, network:,
                  customer_fee_percent:, client_id: }.compact
      payload[:products] = serialize_products(products) unless products.nil?
      Invoice.from(@client.request('POST', '/v1/invoices', payload:))
    end

    def get(invoice_id) = Invoice.from(@client.request('GET', "/v1/invoices/#{segment(invoice_id)}"))

    def list(limit: nil, cursor: nil, status: nil, external_order_id: nil,
             project_id: nil, created_from: nil, created_to: nil)
      filters = validate_list_filters({ limit:, cursor:, status:, external_order_id:, project_id:, created_from:,
                                        created_to: }.compact)
      Page.from(@client.request('GET', '/v1/invoices', query: Signing.query(filters)), item_type: InvoiceListItem)
    end

    def cancel(invoice_id, reason:)
      Invoice.from(@client.request('POST', "/v1/invoices/#{segment(invoice_id)}/cancel",
                                   payload: { reason: validate_reason(reason) }))
    end

    def confirm_payment(invoice_id, currency:, network:)
      required_keywords(currency:, network:)
      Invoice.from(@client.request('POST', "/v1/invoices/#{segment(invoice_id)}/confirm-payment",
                                   payload: { currency:, network: }))
    end

    def simulate_payment(invoice_id, stage:)
      raise ArgumentError, 'Invalid simulation stage' unless %w[paid overpaid underpay cancel paid_late].include?(stage)

      Invoice.from(@client.request('POST', "/v1/sandbox/invoices/#{segment(invoice_id)}/simulate-payment",
                                   payload: { stage: }))
    end

    def each(max_pages: 100, **filters, &block)
      return enum_for(__method__, max_pages: max_pages, **filters) unless block_given?

      Pagination.each(method(:list), filters, max_pages:, &block)
    end

    private

    def required_keywords(**values)
      missing = values.select { |_name, value| !value.is_a?(String) || value.strip.empty? }.keys
      raise ArgumentError, "Required values are missing: #{missing.join(', ')}" unless missing.empty?
    end

    def serialize_products(products)
      raise ArgumentError, 'products must be an array' unless products.is_a?(Array)

      products.map do |item|
        raise ArgumentError, 'products items must respond to to_h' unless item.respond_to?(:to_h)

        item.to_h.transform_keys(&:to_sym).reject do |key, value|
          (key == :description && value.nil?) || key == :image_url || key == :imageUrl
        end
      end
    end
  end

  class Withdrawals < Resource
    def options
      WithdrawalOptions.from(@client.request('GET', '/v1/withdrawals/options'))
    end

    def estimate(currency:, network:, destination_address: nil, amount: nil)
      values = { currency:, network: }
      missing = values.select { |_name, value| !value.is_a?(String) || value.strip.empty? }.keys
      raise ArgumentError, "Required values are missing: #{missing.join(', ')}" unless missing.empty?

      validate_optional_string(:destination_address, destination_address)
      validate_optional_string(:amount, amount)
      payload = { currency:, network:, destination_address:, amount: }.compact
      WithdrawalEstimate.from(@client.request('POST', '/v1/withdrawals/estimate', payload:))
    end

    def create(destination_address:, network:, currency:, amount:, external_order_id:, max_fee: nil)
      values = { destination_address:, network:, currency:, amount:, external_order_id: }
      missing = values.select { |_name, value| !value.is_a?(String) || value.strip.empty? }.keys
      raise ArgumentError, "Required values are missing: #{missing.join(', ')}" unless missing.empty?

      validate_optional_string(:max_fee, max_fee)
      payload = values.merge(max_fee:).compact
      Withdrawal.from(@client.request('POST', '/v1/withdrawals', payload:))
    end

    def get(withdrawal_id) = Withdrawal.from(@client.request('GET', "/v1/withdrawals/#{segment(withdrawal_id)}"))

    def list(limit: nil, cursor: nil, status: nil, external_order_id: nil,
             created_from: nil, created_to: nil)
      filters = validate_list_filters({ limit:, cursor:, status:, external_order_id:, created_from:,
                                        created_to: }.compact)
      Page.from(@client.request('GET', '/v1/withdrawals', query: Signing.query(filters)), item_type: Withdrawal)
    end

    def cancel(withdrawal_id, reason:)
      Withdrawal.from(@client.request('POST', "/v1/withdrawals/#{segment(withdrawal_id)}/cancel",
                                      payload: { reason: validate_reason(reason) }))
    end

    def simulate_completion(withdrawal_id)
      Withdrawal.from(@client.request('POST', "/v1/sandbox/withdrawals/#{segment(withdrawal_id)}/simulate-completion"))
    end

    def each(max_pages: 100, **filters, &block)
      return enum_for(__method__, max_pages: max_pages, **filters) unless block_given?

      Pagination.each(method(:list), filters, max_pages:, &block)
    end

    private

    def validate_optional_string(name, value)
      return if value.nil?
      return if value.is_a?(String) && !value.strip.empty?

      raise ArgumentError, "#{name} must be a non-empty string"
    end
  end

  class CatalogResource < Resource
    def get
      Catalog.from(@client.request('GET', '/v1/catalog', authenticated: false))
    end
  end

  class RatesResource < Resource
    def get(currency: nil, fiat: nil)
      filters = { currency:, fiat: }.compact
      Rates.from(@client.request('GET', '/v1/rates', query: Signing.query(filters)))
    end
  end

  class Projects < Resource
    def payment_methods(project_id)
      ProjectPaymentMethods.from(
        @client.request('GET', "/v1/projects/#{segment(project_id)}/payment-methods")
      )
    end
  end

  class Refunds < Resource
    UNSPECIFIED_STATUS = Object.new.freeze
    private_constant :UNSPECIFIED_STATUS

    def simulate(refund_id, positional_status = UNSPECIFIED_STATUS, status: UNSPECIFIED_STATUS)
      if positional_status.equal?(UNSPECIFIED_STATUS) == status.equal?(UNSPECIFIED_STATUS)
        raise ArgumentError, 'Provide exactly one refund simulation status'
      end

      status = positional_status unless positional_status.equal?(UNSPECIFIED_STATUS)
      unless %w[completed failed cancelled].include?(status)
        raise ArgumentError, 'A terminal refund simulation status is required'
      end

      Refund.from(@client.request('POST', "/v1/sandbox/refunds/#{segment(refund_id)}/simulate", payload: { status: }))
    end

    def create(invoice_id:, mode:, external_order_id:)
      values = { invoice_id:, mode:, external_order_id: }
      missing = values.select { |_name, value| !value.is_a?(String) || value.strip.empty? }.keys
      raise ArgumentError, "Required values are missing: #{missing.join(', ')}" unless missing.empty?
      raise ArgumentError, 'Invalid refund mode' unless [RefundMode::FULL, RefundMode::OVERPAYMENT].include?(mode)

      Refund.from(@client.request('POST', '/v1/refunds', payload: values))
    end

    def get(refund_id) = Refund.from(@client.request('GET', "/v1/refunds/#{segment(refund_id)}"))

    def list(limit: nil, cursor: nil, invoice_id: nil, status: nil, created_from: nil, created_to: nil)
      filters = validate_list_filters({ limit:, cursor:, invoice_id:, status: }.compact)
      validate_period(created_from, created_to)
      filters.merge!({ created_from:, created_to: }.compact)
      Page.from(@client.request('GET', '/v1/refunds', query: Signing.query(filters)), item_type: Refund)
    end

    def each(max_pages: 100, **filters, &block)
      return enum_for(__method__, max_pages: max_pages, **filters) unless block_given?

      Pagination.each(method(:list), filters, max_pages:, &block)
    end

    private

    def validate_period(created_from, created_to)
      from, to = [created_from, created_to].map do |value|
        next if value.nil?

        unless value.is_a?(String) &&
               value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\z/i)
          raise ArgumentError, 'created_from and created_to must be RFC 3339 timestamps'
        end

        Time.iso8601(value)
      end
      raise ArgumentError, 'created_to must be later than created_from' if from && to && from >= to
    end
  end

  class PaymentChannels < Resource
    # Create — or fetch. The same project plus external id answers 200 with the channel that already
    # exists instead of 201 with a duplicate; both are a channel, so a caller never reads the status.
    def create(project_id:, external_id:)
      values = { project_id:, external_id: }
      missing = values.select { |_name, value| !value.is_a?(String) || value.strip.empty? }.keys
      raise ArgumentError, "Required values are missing: #{missing.join(', ')}" unless missing.empty?

      PaymentChannel.from(@client.request('POST', '/v1/payment-channels', payload: values))
    end

    def get(payment_channel_id)
      PaymentChannel.from(@client.request('GET', "/v1/payment-channels/#{segment(payment_channel_id)}"))
    end

    def list(limit: nil, cursor: nil, status: nil, external_id: nil, project_id: nil)
      filters = validate_list_filters({ limit:, cursor:, status:, external_id:, project_id: }.compact)
      Page.from(@client.request('GET', '/v1/payment-channels', query: Signing.query(filters)),
                item_type: PaymentChannel)
    end

    def block(payment_channel_id)
      PaymentChannel.from(@client.request('POST', "/v1/payment-channels/#{segment(payment_channel_id)}/block"))
    end

    def unblock(payment_channel_id)
      PaymentChannel.from(@client.request('POST', "/v1/payment-channels/#{segment(payment_channel_id)}/unblock"))
    end

    # Sandbox only. network is required; stage defaults to confirmed server-side and is omitted from
    # the payload entirely when unset, never sent as null.
    def simulate_deposit(payment_channel_id, amount:, currency:, network:, stage: nil)
      values = { amount:, currency:, network: }
      missing = values.select { |_name, value| !value.is_a?(String) || value.strip.empty? }.keys
      raise ArgumentError, "Required values are missing: #{missing.join(', ')}" unless missing.empty?

      unless stage.nil? || %w[confirming reorged confirmed].include?(stage)
        raise ArgumentError, 'Invalid simulation stage'
      end

      path = "/v1/sandbox/payment-channels/#{segment(payment_channel_id)}/simulate-deposit"
      payload = { amount:, currency:, network:, stage: }.compact
      PaymentChannelDeposit.from(@client.request('POST', path, payload:))
    end

    def each(max_pages: 100, **filters, &block)
      return enum_for(__method__, max_pages: max_pages, **filters) unless block_given?

      Pagination.each(method(:list), filters, max_pages:, &block)
    end
  end

  class PaymentChannelDeposits < Resource
    def get(deposit_id)
      PaymentChannelDeposit.from(@client.request('GET', "/v1/payment-channel-deposits/#{segment(deposit_id)}"))
    end

    # Reads ONE page of the confirmed-deposit feed. Deliberately not named list and deliberately
    # without an iterator: the feed never ends, so a helper that loops until the cursor is empty would
    # either spin forever or stop on the first quiet page and leave reconciliation silently behind.
    # confirmed_from is the initial-sync lower bound only; afterwards resume from the stored cursor.
    def read(limit: nil, cursor: nil, project_id: nil, payment_channel_id: nil, confirmed_from: nil)
      unless confirmed_from.nil? || (confirmed_from.is_a?(Integer) && confirmed_from >= 0)
        raise ArgumentError, 'confirmed_from must be non-negative Unix seconds'
      end

      filters = validate_list_filters({ limit:, cursor:, project_id:, payment_channel_id:,
                                        confirmed_from: }.compact)
      PaymentChannelDepositFeedPage.from(
        @client.request('GET', '/v1/payment-channel-deposits', query: Signing.query(filters))
      )
    end
  end

  class Balances < Resource
    def get = Array(@client.request('GET', '/v1/balances')).map { |item| Balance.from(item) }.freeze
  end

  class System < Resource
    def time = ServerTime.from(@client.request('GET', '/v1/time', authenticated: false))
  end

  module Pagination
    module_function

    def each(fetch, filters, max_pages: 100, &block)
      raise ArgumentError, 'max_pages must be a positive integer' unless max_pages.is_a?(Integer) && max_pages.positive?

      filters = filters.dup
      # Every cursor this walk has requested, not only the previous one: a cycle A -> B -> A
      # repeats a position without two equal cursors in a row.
      used = {}
      used[filters[:cursor]] = true unless filters[:cursor].nil?
      max_pages.times do
        page = fetch.call(**filters)
        page.items.each(&block)
        next_cursor = page.next_cursor
        return if next_cursor.nil? || next_cursor.to_s.empty?
        raise Error, 'Paymos API returned a pagination cursor this walk already used' if used.key?(next_cursor)

        used[next_cursor] = true
        filters[:cursor] = next_cursor
      end
    end
  end
end
