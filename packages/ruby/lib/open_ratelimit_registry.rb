# frozen_string_literal: true

require "json"
require "time"

module OpenRateLimitRegistry
  VERSION = "3.0.0"

  REGISTRY_PATH = File.expand_path("../data/registry.json", __dir__)
  REGISTRY = JSON.parse(File.read(REGISTRY_PATH, encoding: "UTF-8")).fetch("providers").freeze

  DURATION_RE = /(\d+(?:\.\d+)?)(ms|s|m|h|d)/i
  HTTP_STATUS_RE = /\AHTTP\/\d(?:\.\d)?\s+(\d{3})\b/i

  BucketState = Struct.new(
    :name,
    :unit,
    :limit,
    :remaining,
    :used,
    :reset_after_ms,
    :reset_at,
    keyword_init: true
  )

  RateLimitResult = Struct.new(
    :provider,
    :is_limited,
    :limit,
    :remaining,
    :reset_after_ms,
    :reset_at,
    :retry_after_ms,
    :strategy,
    :buckets,
    keyword_init: true
  ) do
    alias_method :limited?, :is_limited

    def to_dict
      {
        "provider" => provider,
        "is_limited" => is_limited,
        "limit" => limit,
        "remaining" => remaining,
        "reset_after_ms" => reset_after_ms,
        "reset_at" => reset_at,
        "retry_after_ms" => retry_after_ms,
        "strategy" => strategy,
        "buckets" => (buckets || {}).transform_values { |b| b.to_h.transform_keys(&:to_s) }
      }
    end
  end

  class << self
    def list_providers
      REGISTRY.keys.sort
    end

    def get_provider(provider_id)
      return nil if provider_id.nil?

      REGISTRY[provider_id.to_s.downcase]
    end

    def detect_provider(headers)
      norm = normalize_headers(headers)
      REGISTRY.each do |pid, spec|
        (spec["detect_headers"] || []).each do |hint|
          return pid if norm.key?(hint.to_s.downcase)
        end
      end
      nil
    end

    def parse_http_headers_text(raw_text)
      status = 200
      headers = {}
      raw_text.to_s.split(/\r?\n/).each do |line|
        trimmed = line.strip
        if trimmed.empty?
          break unless headers.empty?

          next
        end
        if (m = HTTP_STATUS_RE.match(trimmed))
          status = m[1].to_i
          next
        end
        idx = trimmed.index(":")
        if idx && idx > 0
          key = trimmed[0...idx].strip.downcase
          val = (trimmed[(idx + 1)..] || "").strip
          headers[key] = val
        end
      end
      [status, headers]
    end

    def compute_backoff_ms(attempt, base_ms: 1000, max_ms: 60_000, jitter: "full", rng: nil)
      exp = [62, [0, attempt.to_i].max].min
      cap = [max_ms, base_ms * (2**exp)].min.to_f
      return cap.round if jitter.to_s == "none"

      rand_val = rng ? rng.call.to_f : Kernel.rand
      if jitter.to_s == "equal"
        ((cap / 2.0) + (rand_val * (cap / 2.0))).round
      else
        (rand_val * cap).round
      end
    end

    def parse_rate_limit(provider, headers, status_pos = nil, now_ms_pos = nil, status: nil, now_ms: nil)
      actual_status = status.nil? ? (status_pos.nil? ? 200 : status_pos.to_i) : status.to_i
      actual_now_ms = now_ms.nil? ? (now_ms_pos.nil? ? current_time_ms : now_ms_pos.to_i) : now_ms.to_i

      norm = normalize_headers(headers)
      pid = if !provider.nil? && !provider.to_s.empty?
              provider.to_s.downcase
            else
              detect_provider(norm)
            end
      spec = pid ? REGISTRY[pid] : nil

      if spec.nil?
        retry_ms = parse_retry_after_ms(norm["retry-after"], actual_now_ms)
        is_limited = (actual_status == 429)
        return RateLimitResult.new(
          provider: pid,
          is_limited: is_limited,
          limit: nil,
          remaining: nil,
          reset_after_ms: nil,
          reset_at: nil,
          retry_after_ms: is_limited ? (retry_ms.nil? ? 5000 : retry_ms) : nil,
          strategy: "exponential_backoff_jitter",
          buckets: {}
        )
      end

      parsed_buckets = {}
      primary_limit = nil
      primary_remaining = nil
      primary_reset_ms = nil
      primary_reset_at = nil

      (spec["buckets"] || []).each do |b|
        fmt = b["format"]
        state = BucketState.new(
          name: b["name"],
          unit: b["unit"],
          limit: nil,
          remaining: nil,
          used: nil,
          reset_after_ms: nil,
          reset_at: nil
        )

        case fmt
        when "triplet"
          limit_hdr = (b["limit_header"] || "").to_s.downcase
          rem_hdr = (b["remaining_header"] || "").to_s.downcase
          reset_hdr = (b["reset_header"] || "").to_s.downcase
          reset_fmt = (b["reset_format"] || "none").to_s

          state.limit = limit_hdr.empty? ? nil : parse_int_safe(norm[limit_hdr])
          state.remaining = rem_hdr.empty? ? nil : parse_int_safe(norm[rem_hdr])
          if !state.limit.nil? && !state.remaining.nil?
            state.used = [0, state.limit - state.remaining].max
          end
          reset_raw = reset_hdr.empty? ? nil : norm[reset_hdr]
          state.reset_after_ms, state.reset_at = parse_reset(reset_raw, reset_fmt, actual_now_ms)

        when "ratio"
          ratio_hdr = (b["ratio_header"] || "").to_s.downcase
          raw_ratio = ratio_hdr.empty? ? "" : (norm[ratio_hdr] || "")
          if raw_ratio.include?("/")
            used_s, limit_s = raw_ratio.split("/", 2)
            used = parse_int_safe(used_s)
            limit = parse_int_safe(limit_s)
            if !used.nil? && !limit.nil?
              state.used = used
              state.limit = limit
              state.remaining = [0, limit - used].max
            end
          end

        when "ietf_structured"
          struct_hdr = (b["structured_header"] || "").to_s.downcase
          pol_hdr = (b["policy_header"] || "").to_s.downcase
          rl_raw = struct_hdr.empty? ? "" : (norm[struct_hdr] || "")
          pol_raw = pol_hdr.empty? ? "" : (norm[pol_hdr] || "")

          r_match = /\br=(\d+)/.match(rl_raw)
          t_match = /\bt=(\d+)/.match(rl_raw)
          q_match = /\bq=(\d+)/.match(pol_raw)

          state.remaining = r_match ? parse_int_safe(r_match[1]) : nil
          state.limit = q_match ? parse_int_safe(q_match[1]) : nil
          if !state.limit.nil? && !state.remaining.nil?
            state.used = [0, state.limit - state.remaining].max
          end
          if t_match
            state.reset_after_ms, state.reset_at = parse_reset(t_match[1], "delta_seconds", actual_now_ms)
          end
        end

        if !state.limit.nil? || !state.remaining.nil? || !state.reset_after_ms.nil?
          parsed_buckets[b["name"]] = state
          primary_limit = state.limit if primary_limit.nil? && !state.limit.nil?
          primary_remaining = state.remaining if primary_remaining.nil? && !state.remaining.nil?
          if primary_reset_ms.nil? && !state.reset_after_ms.nil?
            primary_reset_ms = state.reset_after_ms
            primary_reset_at = state.reset_at
          end
        end
      end

      retry_cfg = spec["retry"]
      retry_header = (retry_cfg["retry_after_header"] || "retry-after").to_s.downcase
      retry_after_ms = retry_header.empty? ? nil : parse_retry_after_ms(norm[retry_header], actual_now_ms)

      is_limited = (retry_cfg["status_codes"] || []).include?(actual_status)
      if pid == "github" && actual_status == 403
        is_limited = (primary_remaining == 0) || !retry_after_ms.nil?
      end

      strategy = (retry_cfg["strategy"] || "exponential_backoff_jitter").to_s
      if is_limited && retry_after_ms.nil?
        retry_after_ms = if strategy == "wait_until_reset" && !primary_reset_ms.nil?
                           primary_reset_ms
                         else
                           retry_cfg.key?("default_backoff_ms") ? retry_cfg["default_backoff_ms"] : 1000
                         end
      end

      RateLimitResult.new(
        provider: pid,
        is_limited: is_limited,
        limit: primary_limit,
        remaining: primary_remaining,
        reset_after_ms: primary_reset_ms,
        reset_at: primary_reset_at,
        retry_after_ms: is_limited ? retry_after_ms : nil,
        strategy: strategy,
        buckets: parsed_buckets
      )
    end

    private

    def current_time_ms
      (Time.now.to_r * 1000).round
    end

    def normalize_headers(headers)
      out = {}
      return out if headers.nil?

      headers.each do |k, v|
        next if v.nil?

        val_str = v.is_a?(Array) ? v.map(&:to_s).join(", ") : v.to_s
        out[k.to_s.downcase] = val_str.strip
      end
      out
    end

    def parse_int_safe(val)
      return nil if val.nil?
      return val if val.is_a?(Integer)
      return (val.finite? ? val.to_i : nil) if val.is_a?(Float)

      s = val.to_s.strip
      return nil if s.empty?

      f = Float(s)
      f.finite? ? f.to_i : nil
    rescue ArgumentError, TypeError
      nil
    end

    def parse_duration_ms(val)
      return nil if val.nil?

      s = val.to_s
      return nil if s.empty?

      total = 0.0
      matched = false
      s.scan(DURATION_RE) do |amt_s, unit_s|
        matched = true
        amt = amt_s.to_f
        case unit_s.downcase
        when "ms" then total += amt
        when "s"  then total += amt * 1000.0
        when "m"  then total += amt * 60_000.0
        when "h"  then total += amt * 3_600_000.0
        when "d"  then total += amt * 86_400_000.0
        end
      end
      matched ? total.round : nil
    end

    def parse_retry_after_ms(raw, now_ms)
      return nil if raw.nil?

      s = raw.to_s.strip
      return nil if s.empty?

      begin
        num = Float(s)
        return [0, (num * 1000.0).round].max if num.finite?

        return nil
      rescue ArgumentError, TypeError
        # Fall through to HTTP-date parsing
      end

      t = parse_http_date(s)
      return nil if t.nil?

      target_ms = (t.to_r * 1000).round
      [0, target_ms - now_ms].max
    end

    def parse_http_date(str)
      Time.httpdate(str)
    rescue ArgumentError
      begin
        Time.rfc2822(str)
      rescue ArgumentError
        begin
          Time.iso8601(str)
        rescue ArgumentError
          nil
        end
      end
    end

    def parse_reset(raw, format, now_ms)
      return [nil, nil] if raw.nil? || raw.to_s.empty? || format == "none"

      case format
      when "epoch_milliseconds"
        ms = parse_int_safe(raw)
        return [nil, nil] if ms.nil?

        [[0, ms - now_ms].max, format_iso_utc_from_ms(ms)]
      when "epoch_seconds"
        sec = parse_int_safe(raw)
        return [nil, nil] if sec.nil?

        target_ms = sec * 1000
        [[0, target_ms - now_ms].max, format_iso_utc_from_ms(target_ms)]
      when "delta_seconds"
        sec = parse_int_safe(raw)
        return [nil, nil] if sec.nil?

        ms = [0, sec * 1000].max
        [ms, format_iso_utc_from_ms(now_ms + ms)]
      when "rfc3339"
        begin
          t = Time.iso8601(raw.to_s)
          target_ms = (t.to_r * 1000).round
          [[0, target_ms - now_ms].max, format_iso_utc_from_ms(target_ms)]
        rescue ArgumentError, TypeError
          [nil, nil]
        end
      when "duration_string"
        ms = parse_duration_ms(raw)
        return [nil, nil] if ms.nil?

        [ms, format_iso_utc_from_ms(now_ms + ms)]
      else
        [nil, nil]
      end
    end

    def format_iso_utc_from_ms(ms)
      Time.at(Rational(ms, 1000)).utc.iso8601(3)
    end
  end

  class RateLimitTracker
    def initialize(clock_pos = nil, clock_ms: nil, &block)
      @clock_ms = clock_ms || clock_pos || block || -> { (Time.now.to_r * 1000).round }
      @state = {}
    end

    def update(provider, headers, status_pos = nil, key_pos = nil, status: nil, key: nil)
      actual_status = status.nil? ? (status_pos.nil? ? 200 : status_pos.to_i) : status.to_i
      actual_key = key.nil? ? key_pos : key
      now = @clock_ms.call.to_i
      result = OpenRateLimitRegistry.parse_rate_limit(provider, headers, status: actual_status, now_ms: now)
      slot = if !actual_key.nil? && !actual_key.to_s.empty?
               actual_key.to_s
             elsif !result.provider.nil? && !result.provider.empty?
               result.provider
             else
               "default"
             end
      @state[slot] = [now, result]
      result
    end

    def get_delay_ms(key, min_remaining_pos = nil, min_remaining: nil)
      min_rem = min_remaining.nil? ? (min_remaining_pos.nil? ? 1 : min_remaining_pos.to_i) : min_remaining.to_i
      entry = @state[key.to_s]
      return 0 unless entry

      recorded_ms, result = entry
      elapsed = [0, @clock_ms.call.to_i - recorded_ms].max
      if result.is_limited && !result.retry_after_ms.nil?
        return [0, result.retry_after_ms - elapsed].max
      end
      if !result.remaining.nil? && result.remaining < min_rem && !result.reset_after_ms.nil?
        return [0, result.reset_after_ms - elapsed].max
      end
      0
    end

    def clear(key = nil)
      if key.nil?
        @state.clear
      else
        @state.delete(key.to_s)
      end
    end

    def snapshot
      @state.transform_values { |(_, res)| res.to_dict }
    end
  end
end
