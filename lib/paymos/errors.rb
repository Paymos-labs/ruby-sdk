# frozen_string_literal: true

require 'json'
require 'time'

module Paymos
  class Error < StandardError; end
  class ConfigurationError < Error; end
  class SignatureMismatchError < Error; end
  class TimestampSkewError < Error; end

  class ApiError < Error
    attr_reader :status, :body, :headers, :problem

    def initialize(status, body, headers = {})
      @status = status
      @body = body.to_s
      @headers = headers.to_h.transform_keys { |key| key.to_s.downcase }
      @problem = parse_problem(@body)
      super("Paymos API #{status}: #{detail}")
    end

    def errors
      value = problem.is_a?(Hash) ? problem['errors'] : nil
      value.is_a?(Array) ? value : []
    end

    def code
      problem&.fetch('code', nil).to_s
    end

    def field
      problem&.fetch('field', nil)
    end

    def actual_fee
      value = problem&.fetch('actual_fee', nil)
      value.is_a?(String) ? value : nil
    end

    def max_fee
      value = problem&.fetch('max_fee', nil)
      value.is_a?(String) ? value : nil
    end

    def existing_withdrawal_id
      value = problem&.fetch('existing_withdrawal_id', nil)
      value.is_a?(String) ? value : nil
    end

    def conflicting_fields
      value = problem.is_a?(Hash) ? problem['conflicting_fields'] : nil
      value.is_a?(Array) ? value.grep(String) : []
    end

    def detail
      value = problem&.fetch('detail', nil)
      value ||= code unless code.empty?
      value ||= problem&.fetch('title', nil)
      value ||= body unless body.empty?
      value || 'empty response'
    end

    def retry_after_seconds(now: Time.now)
      value = headers['retry-after']
      return nil if value.nil? || value.empty?
      return value.to_i if value.match?(/\A\d+\z/)

      [(Time.httpdate(value) - now).ceil, 0].max
    rescue ArgumentError
      nil
    end

    private

    def parse_problem(value)
      parsed = value.empty? ? nil : JSON.parse(value)
      canonical_problem?(parsed) ? parsed : nil
    rescue JSON::ParserError
      nil
    end

    def canonical_problem?(value)
      value.is_a?(Hash) && value['type'].is_a?(String) && value['title'].is_a?(String) &&
        value['status'].is_a?(Integer) && value['status'] == status &&
        value['detail'].is_a?(String) && value['code'].is_a?(String)
    end
  end

  class ValidationError < ApiError; end
  class AuthenticationError < ApiError; end

  # A 403: the credential was accepted, something else refused. Deliberately a SUBCLASS of
  # AuthenticationError so existing rescue blocks keep working, and deliberately its own class
  # because the remedy is usually not "fix the key": 403 carries wrong-key-type
  # (payout_key_required, payment_key_required, forbidden) next to plain business
  # state (whitelist_required, merchant_suspended, widget_inactive, terminal_not_enabled,
  # not_sandbox). An unwhitelisted payout address reported as an authentication failure sends the
  # on-call engineer to rotate perfectly good credentials. Switch on `code` for the remedy.
  class PermissionError < AuthenticationError; end
  class NotFoundError < ApiError; end
  class ConflictError < ApiError; end
  class GoneError < ApiError; end
  class RateLimitError < ApiError; end
  class ServerError < ApiError; end
  class UnavailableError < ServerError; end

  ERROR_TYPES = {
    400 => ValidationError,
    401 => AuthenticationError,
    403 => PermissionError,
    404 => NotFoundError,
    409 => ConflictError,
    410 => GoneError,
    429 => RateLimitError,
    503 => UnavailableError
  }.freeze

  def self.api_error(status, body, headers = {})
    type = ERROR_TYPES.fetch(status, status >= 500 ? ServerError : ApiError)
    type.new(status, body, headers)
  end
end
