# frozen_string_literal: true

# Run against an installed platform gem, not this checkout: renders a SQLite report with the library in the gem.
#   ruby test/bundled_smoke.rb <path to a Reporting checkout>
require 'majorsilence_reporting/report_native'

abort 'the gem has no library' unless RdlLibrary.bundled_path
root = File.expand_path(ARGV.fetch(0))
report = ReportNative.new(RdlLibrary.load, "#{root}/ReportTests/Reports/PushedDataCalculatedFieldTest.rdl")
report.set_connection_string("Data Source=#{root}/Examples/northwindEF.db")
csv = report.export_to_memory('csv')
abort "the report has no data: #{csv.inspect}" unless csv.include?('ALFKI')
puts "ok: #{RdlLibrary.bundled_path}"
