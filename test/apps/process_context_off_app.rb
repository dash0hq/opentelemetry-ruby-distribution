# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

# Prints how many process context mappings this process has.

require_relative '../support/process_context_reader'

puts "MAPPINGS #{ProcessContextReader.mappings.size}"
