# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "open_ratelimit_registry"
  spec.version = "3.0.0"
  spec.authors = ["Burak Celik"]
  spec.summary = "Zero-dependency parser and proactive tracker for HTTP API rate-limit headers"
  spec.description = "Machine-readable registry, proactive RateLimitTracker, and zero-dependency parser for 30+ HTTP API rate-limit header specifications."
  spec.homepage = "https://github.com/Burakceliks/open-ratelimit-registry"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.0"

  spec.files = Dir["lib/**/*.rb", "data/*.json", "README.md"]
  spec.require_paths = ["lib"]
end
