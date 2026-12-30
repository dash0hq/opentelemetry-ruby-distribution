# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'google/protobuf'
require 'google/protobuf/descriptor_pb'
require 'opentelemetry/proto/common/v1/common_pb'
require 'opentelemetry/proto/resource/v1/resource_pb'

# The ProcessContext message, built with a protobuf library so tests check the
# distribution's own encoder against an independent one.
module ProcessContextMessage
  NAME = 'opentelemetry.proto.processcontext.v1development.ProcessContext'

  def self.field(name, number, label, type)
    Google::Protobuf::FieldDescriptorProto.new(
      name: name, number: number, label: label, type: :TYPE_MESSAGE, type_name: type
    )
  end

  file = Google::Protobuf::FileDescriptorProto.new(
    name: 'opentelemetry/proto/processcontext/v1development/process_context.proto',
    package: 'opentelemetry.proto.processcontext.v1development',
    syntax: 'proto3',
    dependency: %w[opentelemetry/proto/common/v1/common.proto opentelemetry/proto/resource/v1/resource.proto],
    message_type: [
      Google::Protobuf::DescriptorProto.new(
        name: 'ProcessContext',
        field: [
          field('resource', 1, :LABEL_OPTIONAL, '.opentelemetry.proto.resource.v1.Resource'),
          field('attributes', 2, :LABEL_REPEATED, '.opentelemetry.proto.common.v1.KeyValue')
        ]
      )
    ]
  )
  pool = Google::Protobuf::DescriptorPool.generated_pool
  pool.add_serialized_file(Google::Protobuf::FileDescriptorProto.encode(file))
  MESSAGE = pool.lookup(NAME).msgclass

  # Decodes +payload+ into { resource: {...}, attributes: {...} }.
  def self.decode(payload)
    message = MESSAGE.decode(payload)
    { resource: to_hash(message.resource&.attributes), attributes: to_hash(message.attributes) }
  end

  def self.to_hash(key_values)
    key_values.to_a.to_h { |key_value| [key_value.key, to_ruby(key_value.value)] }
  end

  def self.to_ruby(any_value)
    return any_value.array_value.values.map { |value| to_ruby(value) } if any_value.value == :array_value

    any_value.public_send(any_value.value)
  end
end
