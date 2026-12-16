# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'json'
require 'socket'

# Serves one fixture scenario's cloud metadata on a loopback port, as the
# fixtures' layout in oss-internal describes, and records every request: ECS task
# metadata and IMDS for AWS, the metadata server for GCP.
class FakeMetadataServer
  attr_reader :requests

  # @param ecs [Hash, nil] `behavior:` 'answers' (with `container:` and
  #   `task:` bodies), 'error' (with `status:`) or 'timeout'
  # @param imds [Hash, nil] the parsed imds.json
  # @param gcp [Hash, nil] the parsed metadata.json of a GCP scenario
  def initialize(ecs: nil, imds: nil, gcp: nil)
    @ecs = ecs
    @imds = imds
    @gcp = gcp
    @requests = []
    @held = []
    @mutex = Mutex.new
    @server = TCPServer.new('127.0.0.1', 0)
  end

  def start
    @thread = Thread.new { accept_loop }
    "http://127.0.0.1:#{@server.addr[1]}"
  end

  def stop
    @server.close
    @thread&.kill
    @mutex.synchronize { @held.each { |socket| socket.close unless socket.closed? } }
  end

  private

  def accept_loop
    loop do
      socket = @server.accept
      Thread.new(socket) { |client| handle(client) }
    end
  rescue IOError, SystemCallError
    nil
  end

  def handle(socket)
    method, path, headers = read_request(socket)
    @mutex.synchronize { @requests << "#{method} #{path}" }
    status, body, response_headers = response_for(method, path, headers)
    if status.nil?
      # Accept the connection and never answer.
      @mutex.synchronize { @held << socket }
      return
    end
    extra = (response_headers || {}).map { |name, value| "#{name}: #{value}\r\n" }.join
    socket.write("HTTP/1.1 #{status} X\r\nContent-Length: #{body.bytesize}\r\n#{extra}Connection: close\r\n\r\n#{body}")
    socket.close
  rescue IOError, SystemCallError
    nil
  end

  def read_request(socket)
    method, path = socket.gets.to_s.split
    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.split(':', 2)
      headers[name.strip.downcase] = value.to_s.strip
    end
    length = headers['content-length'].to_i
    socket.read(length) if length.positive?
    [method, path, headers]
  end

  # Returns the status, body and extra headers, or nil to never answer.
  def response_for(method, path, headers)
    return gcp_response(path, headers) if path.start_with?('/computeMetadata/') && @gcp
    return ecs_response(path) if path.start_with?('/v4/') && @ecs
    return imds_response(method, path, headers) if path.start_with?('/latest/') && @imds

    [404, '']
  end

  def ecs_response(path)
    case @ecs[:behavior]
    when 'timeout' then nil
    when 'error' then [@ecs[:status], '']
    else [200, path.end_with?('/task') ? @ecs[:task] : @ecs[:container]]
    end
  end

  def imds_response(method, path, headers)
    return nil if @imds['behavior'] == 'timeout'
    return [200, @imds['token']] if method == 'PUT' && path == '/latest/api/token'

    route = @imds.fetch('routes', {})[path]
    if method == 'GET' && !route.nil? && headers['x-aws-ec2-metadata-token'] == @imds['token']
      return [200, route.is_a?(String) ? route : JSON.generate(route)]
    end

    [404, '']
  end

  def gcp_response(path, headers)
    return nil if @gcp['timeout']
    return [403, ''] unless headers['metadata-flavor'] == 'Google'

    flavor = @gcp.fetch('flavor', true) ? { 'Metadata-Flavor' => 'Google' } : {}
    return [404, '', flavor] if path.include?('?')

    relative = path.delete_prefix('/computeMetadata/v1/')
    value = @gcp.fetch('responses', {})[relative]
    return [200, value, flavor] unless value.nil?

    status = @gcp.fetch('errors', {})[relative]
    [status || 404, '', flavor]
  end
end
