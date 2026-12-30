# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

module Dash0
  module OpenTelemetry
    module ProcessContext
      # Encodes the `opentelemetry.proto.processcontext.v1development.ProcessContext`
      # message without a protobuf library.
      module Encoder
        VARINT = 0
        FIXED64 = 1
        LENGTH_DELIMITED = 2
        INT64_RANGE = (-(2**63)..((2**63) - 1))

        module_function

        # @param resource [Hash] resource attributes
        # @param attributes [Hash] attributes for the reader that are not part of
        #   the resource
        # @return [String] the binary message
        def encode(resource, attributes = {})
          message(1, key_values(1, resource)) + key_values(2, attributes)
        end

        # Encodes each attribute as a KeyValue in the repeated field +field+.
        # Leaves out attributes with an empty key or a value OTLP cannot carry.
        def key_values(field, attributes)
          attributes.each_with_object(''.b) do |(key, value), out|
            encoded = any_value(value)
            next if encoded.nil? || key.to_s.empty?

            out << message(field, string(1, key.to_s) + message(2, encoded))
          end
        end

        # The body of an AnyValue, or nil when the type is not supported.
        def any_value(value)
          case value
          when String, Symbol then string(1, value.to_s)
          when true, false then tag(2, VARINT) + varint(value ? 1 : 0)
          when Integer then tag(3, VARINT) + varint(value) if INT64_RANGE.cover?(value)
          when Float then tag(4, FIXED64) + [value].pack('E')
          when Array then array_value(value)
          end
        end

        def array_value(values)
          encoded = values.map { |value| any_value(value) }
          message(5, encoded.map { |body| message(1, body) }.join) unless encoded.include?(nil)
        end

        # Protobuf strings must be valid UTF-8; a reader rejects the whole message otherwise.
        def string(field, value)
          text = if value.encoding == Encoding::BINARY
                   value.dup.force_encoding(Encoding::UTF_8)
                 else
                   value.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
                 end
          message(field, text.scrub.b)
        end

        def message(field, body)
          tag(field, LENGTH_DELIMITED) + varint(body.bytesize) + body
        end

        def tag(field, wire_type)
          varint((field << 3) | wire_type)
        end

        # Negative numbers are encoded as their 64-bit two's complement.
        def varint(number)
          number &= 0xFFFF_FFFF_FFFF_FFFF
          bytes = []
          while number > 0x7F
            bytes << ((number & 0x7F) | 0x80)
            number >>= 7
          end
          (bytes << number).pack('C*')
        end
      end
    end
  end
end
