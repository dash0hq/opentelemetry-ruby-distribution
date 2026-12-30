# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

# Reads the process context of this process the way a profiler does: find the
# mapping in /proc, then follow the header to the payload (OTEP 4719, "Reading
# Protocol"). Reading only the own process needs no ptrace permission.
module ProcessContextReader
  MAPPING_NAMES = ['[anon_shmem:OTEL_CTX]', '[anon:OTEL_CTX]', '/memfd:OTEL_CTX'].freeze
  HEADER_FORMAT = 'a8LLQQ'
  HEADER_BYTES = 32

  module_function

  # One hash per mapping: name, version, published_at and payload.
  def read
    mappings.map do |address, name|
      signature, version, size, published_at, pointer = memory(address, HEADER_BYTES).unpack(HEADER_FORMAT)
      raise "unexpected signature #{signature.inspect}" unless signature == 'OTEL_CTX'

      { name: name, version: version, published_at: published_at, payload: memory(pointer, size) }
    end
  end

  def mappings
    File.readlines('/proc/self/maps', chomp: true).filter_map do |line|
      range, _permissions, _offset, _device, _inode, name = line.split(' ', 6)
      [range.split('-').first.hex, name] if name&.start_with?(*MAPPING_NAMES)
    end
  end

  def memory(address, size)
    File.open('/proc/self/mem', 'rb') { |file| file.pread(size, address) }
  end
end
