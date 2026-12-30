# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'dash0/opentelemetry/process_context/encoder'
require_relative '../../../support/process_context_message'

class ProcessContextEncoderTest < Minitest::Test
  Encoder = Dash0::OpenTelemetry::ProcessContext::Encoder

  FIXTURES = JSON.parse(File.read(File.expand_path('../../../fixtures/process_context/payloads.json', __dir__)))

  FIXTURES.each do |fixture|
    define_method("test_fixture_#{fixture['name']}") do
      payload = Encoder.encode(to_attributes(fixture['resource']), to_attributes(fixture['attributes']))

      assert_equal fixture['payload_hex'], payload.unpack1('H*')
    end
  end

  def test_replaces_invalid_utf8
    invalid = "caf\xE9".b

    assert_equal({ 'a' => "caf\uFFFD", 'b' => "caf\uFFFD" },
                 decode('a' => invalid, 'b' => invalid.dup.force_encoding(Encoding::UTF_8)))
  end

  def test_transcodes_other_encodings
    assert_equal({ 'a' => "caf\u00E9" }, decode('a' => "caf\u00E9".encode(Encoding::ISO_8859_1)))
  end

  def test_leaves_out_attributes_it_cannot_encode
    attributes = { 'nil' => nil, 'hash' => {}, 'big' => 2**63, 'mixed' => ['a', nil], '' => 'no key', 'kept' => 'yes' }

    assert_equal({ 'kept' => 'yes' }, decode(attributes))
  end

  private

  def decode(resource)
    ProcessContextMessage.decode(Encoder.encode(resource))[:resource]
  end

  def to_attributes(key_values)
    key_values.to_h { |key_value| [key_value['key'], to_ruby(key_value['value'])] }
  end

  # Converts an OTLP/JSON AnyValue, which carries integers as strings.
  def to_ruby(any_value)
    type, value = any_value.first
    case type
    when 'intValue' then Integer(value)
    when 'arrayValue' then value.fetch('values', []).map { |item| to_ruby(item) }
    else value
    end
  end
end
