# frozen_string_literal: true

require_relative "lib/sungakopay/version"

Gem::Specification.new do |s|
  s.name = "sungakopay"
  s.version = SungakoPay::VERSION
  s.summary = "Official SungakoPay Ruby SDK"
  s.description = "Official SungakoPay Ruby SDK, generated from the Partner API OpenAPI contract. Works with Rails, Sinatra and plain Ruby."
  s.authors = ["Sungako Technologies"]
  s.homepage = "https://sungakopay.com/sdks"
  s.license = "Apache-2.0"
  s.required_ruby_version = ">= 3.0"
  s.files = Dir["lib/**/*.rb"] + %w[README.md CHANGELOG.md LICENSE NOTICE]
  s.require_paths = ["lib"]
  s.metadata = {
    "source_code_uri" => "https://github.com/Sungako/sungakopay-sdk",
    "changelog_uri" => "https://github.com/Sungako/sungakopay-sdk/blob/main/ruby/CHANGELOG.md",
    "documentation_uri" => "https://sungakopay.com/developers/integration-guide.md",
    "rubygems_mfa_required" => "true",
  }
end
