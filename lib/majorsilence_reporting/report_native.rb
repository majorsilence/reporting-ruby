# frozen_string_literal: true

require 'fiddle'
require 'fiddle/import'
require 'rbconfig'
require 'tempfile'

# Ruby Fiddle wrapper for the rdlnative shared library.
#
# Loads the Majorsilence Reporting engine in-process via Fiddle — no subprocess
# is spawned, no .NET runtime is required on the host.
#
# Platform-specific library filenames:
#   Linux:   librdlnative.so
#   macOS:   librdlnative.dylib
#   Windows: rdlnative.dll
#
# Usage:
#   require 'majorsilence_reporting/report_native'
#
#   lib = RdlLibrary.load('/path/to/librdlnative.so')
#
#   rpt = ReportNative.new(lib, '/path/to/report.rdl')
#   rpt.set_parameter('Country', 'Germany')
#   rpt.set_connection_string('Data Source=myserver.db')
#
#   # Export to a file
#   rpt.export('pdf', '/tmp/output.pdf')
#
#   # Export to bytes
#   data = rpt.export_to_memory('pdf')
#
# Supported export types: "pdf", "csv", "xlsx", "xlsx_table", "xml", "rtf",
#                         "tif", "tifb", "html", "mht"

module RdlLibrary
  extend Fiddle::Importer

  # The rdlnative library inside a platform gem, or nil in the plain gem.
  def self.bundled_path
    ext = case RbConfig::CONFIG['host_os']
          when /darwin/ then 'dylib'
          when /mswin|mingw/ then 'dll'
          else 'so'
          end
    path = File.join(__dir__, 'native', "rdlnative.#{ext}")
    path if File.file?(path)
  end

  # Without an argument: RDLNATIVE_LIB if it is set, otherwise the library that came with the gem.
  def self.default_path
    env = ENV.fetch('RDLNATIVE_LIB', '')
    return env unless env.empty?

    bundled_path or raise LoadError, "this gem has no rdlnative library for #{RUBY_PLATFORM}. Download it from " \
      'https://github.com/majorsilence/Reporting/releases and pass its path to load, or set RDLNATIVE_LIB.'
  end

  # Load the rdlnative shared library and initialize the engine.
  # Returns a Hash of bound Fiddle::Function objects.
  # Call this once per process before creating any ReportNative instances.
  def self.load(lib_path = default_path)
    lib_path = File.expand_path(lib_path)
    lib_dir  = File.dirname(lib_path)

    # Tell the C# resolver where to find P/Invoke sibling libraries (libSkiaSharp.so,
    # libe_sqlite3.so, etc.) — must be set before rdl_init() is called.
    ENV['RDLNATIVE_LIB_DIR'] = lib_dir

    # Pre-load all shared libraries in the directory with RTLD_GLOBAL (Fiddle's
    # default).  On .NET 10+, libSystem.Native.so and sibling P/Invoke targets are
    # shared libraries — they must be globally visible before rdlnative.so runs.
    ext = RUBY_PLATFORM =~ /darwin/ ? '*.dylib' : '*.so'
    Dir.glob(File.join(lib_dir, ext)).sort.each do |f|
      begin Fiddle.dlopen(f) rescue Fiddle::DLError; end
    end

    handle = Fiddle.dlopen(lib_path)

    fns = {
      rdl_init: Fiddle::Function.new(
        handle['rdl_init'], [], Fiddle::TYPE_INT
      ),
      rdl_report_open: Fiddle::Function.new(
        handle['rdl_report_open'],
        [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
        Fiddle::TYPE_VOIDP
      ),
      rdl_report_set_param: Fiddle::Function.new(
        handle['rdl_report_set_param'],
        [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
        Fiddle::TYPE_INT
      ),
      rdl_dataset_set_field: Fiddle::Function.new(
        handle['rdl_dataset_set_field'],
        [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
        Fiddle::TYPE_INT
      ),
      rdl_dataset_commit_row: Fiddle::Function.new(
        handle['rdl_dataset_commit_row'],
        [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
        Fiddle::TYPE_INT
      ),
      rdl_report_render_file: Fiddle::Function.new(
        handle['rdl_report_render_file'],
        [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
        Fiddle::TYPE_INT
      ),
      rdl_free: Fiddle::Function.new(
        handle['rdl_free'], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOID
      ),
      rdl_report_close: Fiddle::Function.new(
        handle['rdl_report_close'], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOID
      ),
      rdl_last_error: Fiddle::Function.new(
        handle['rdl_last_error'], [], Fiddle::TYPE_VOIDP
      ),
    }

    ret = fns[:rdl_init].call
    raise "rdl_init failed: #{rdl_last_error_str(fns)}" unless ret.zero?

    fns
  end

  # Fiddle returns a TYPE_VOIDP result as a Fiddle::Pointer on current Rubies and as an Integer
  # address on older ones, so never call Integer methods (zero?) on it directly.
  def self.address_of(value)
    return 0 if value.nil?

    value.respond_to?(:to_i) ? value.to_i : value
  end

  def self.null_pointer?(value)
    address_of(value).zero?
  end

  def self.rdl_last_error_str(fns)
    ptr = fns[:rdl_last_error].call
    return 'unknown error' if null_pointer?(ptr)

    Fiddle::Pointer.new(address_of(ptr)).to_s
  end
end

class ReportNative
  VALID_TYPES = %w[pdf csv xlsx xlsx_table xml rtf tif tifb html mht].freeze

  def initialize(fns, report_path)
    @fns               = fns
    @report_path       = report_path
    @connection_string = nil
    @parameters        = {}
    @data_sets         = {}
  end

  # Set a report parameter value.
  #   name  - parameter name as declared in the RDL
  #   value - parameter value (string)
  def set_parameter(name, value)
    @parameters[name] = value
  end

  # Override the connection string defined in the RDL.
  def set_connection_string(connection_string)
    @connection_string = connection_string
  end

  # Supply in-memory data for a named dataset, bypassing any database query.
  #   dataset_name - name of the DataSet element in the RDL (e.g. "Data")
  #   rows         - Array of Hashes mapping field name => value (all values as strings).
  #                  Field names must match the <Field Name="..."> values in the RDL.
  #
  # SkipDatabaseSchemaValidation is set automatically when dataset rows are present,
  # so no DB connection is needed at parse or render time.
  #
  # Note: rdlnative 27+ ignores a dataset whose +rows+ array is empty, so the
  # report's own query runs instead. Pass at least one row to inject.
  #
  # Example:
  #   rpt.add_data('Data', [
  #     { 'Product' => 'Chai',  'Amount' => '1250.00' },
  #     { 'Product' => 'Chang', 'Amount' =>  '980.50' },
  #   ])
  def add_data(dataset_name, rows)
    @data_sets[dataset_name] = rows
  end

  # Render the report and save it to export_path.
  #   type        - output format (defaults to "pdf")
  #   export_path - destination file path
  def export(type, export_path)
    fmt = VALID_TYPES.include?(type) ? type : 'pdf'
    with_handle do |h|
      ret = @fns[:rdl_report_render_file].call(h, c_str(export_path), c_str(fmt))
      raise_last_error('rdl_report_render_file') unless ret.zero?
    end
  end

  # Render the report and return the output.
  # Returns a binary String for all formats.
  #   type - output format (defaults to "pdf")
  def export_to_memory(type)
    fmt = VALID_TYPES.include?(type) ? type : 'pdf'
    tmp = Tempfile.new(['rdlnative', ".#{fmt}"], binmode: true)
    tmp_path = tmp.path
    tmp.close
    begin
      export(fmt, tmp_path)
      File.binread(tmp_path)
    ensure
      File.delete(tmp_path) if File.exist?(tmp_path)
    end
  end

  private

  # Open a native handle, yield it with params and dataset rows applied, then close it.
  def with_handle
    cs_ptr = @connection_string ? c_str(@connection_string) : Fiddle::NULL
    h = @fns[:rdl_report_open].call(c_str(@report_path), cs_ptr)
    raise_last_error('rdl_report_open') if RdlLibrary.null_pointer?(h)
    begin
      @parameters.each do |name, value|
        ret = @fns[:rdl_report_set_param].call(h, c_str(name), c_str(value))
        raise_last_error('rdl_report_set_param') unless ret.zero?
      end
      @data_sets.each do |ds_name, rows|
        ds_ptr = c_str(ds_name)
        rows.each do |row|
          row.each do |field, value|
            ret = @fns[:rdl_dataset_set_field].call(h, ds_ptr, c_str(field.to_s), c_str(value.to_s))
            raise_last_error('rdl_dataset_set_field') unless ret.zero?
          end
          ret = @fns[:rdl_dataset_commit_row].call(h, ds_ptr)
          raise_last_error('rdl_dataset_commit_row') unless ret.zero?
        end
      end
      yield h
    ensure
      @fns[:rdl_report_close].call(h)
    end
  end

  def c_str(str)
    Fiddle::Pointer[str.encode('UTF-8') + "\0"]
  end

  def raise_last_error(fn)
    ptr = @fns[:rdl_last_error].call
    msg = RdlLibrary.null_pointer?(ptr) ? 'unknown error' : Fiddle::Pointer.new(RdlLibrary.address_of(ptr)).to_s
    raise "#{fn} failed: #{msg}"
  end
end
