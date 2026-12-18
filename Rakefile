# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'rake/testtask'

Rake::TestTask.new(:test) do |t|
  t.libs << 'test'
  t.libs << 'lib'
  t.test_files = FileList['test/test_*.rb']
end

task default: :test

# ── Platform gems ────────────────────────────────────────────────────────────
# One gem per platform with the rdlnative library inside, next to the plain gem that `rake build` makes (which has
# none, and is what any other platform gets). The libraries come from the Reporting release pinned in
# native.sha256; update that file with .github/scripts/pin-native.sh.
NATIVE_GEMS = {
  'x86_64-linux-gnu'  => %w[linux-x64 linux-x64],
  'aarch64-linux-gnu' => %w[linux-arm64 linux-arm64],
  'x86_64-darwin'     => %w[osx osx-x64],
  'arm64-darwin'      => %w[osx osx-arm64],
  'x64-mingw-ucrt'    => %w[windows-x64 win-x64]
}.freeze

# Downloads the zip for +asset+ (linux-x64, osx, ...) into tmp/native once, and checks it.
def native_zip(asset)
  require 'digest'
  require 'open-uri'
  sha, name = File.readlines('native.sha256', chomp: true).map(&:split).find { |_, n| n.end_with?("-majorsilence-reporting-rdlnative-#{asset}.zip") }
  raise "native.sha256 has no #{asset} asset" unless name

  zip = File.join('tmp', 'native', name)
  unless File.file?(zip) && Digest::SHA256.file(zip).hexdigest == sha
    tag = "v#{name.delete_suffix("-majorsilence-reporting-rdlnative-#{asset}.zip")}"
    FileUtils.mkdir_p(File.dirname(zip))
    URI.parse("https://github.com/majorsilence/Reporting/releases/download/#{tag}/#{name}").open do |io|
      IO.copy_stream(io, zip)
    end
    raise "#{name}: checksum does not match native.sha256" unless Digest::SHA256.file(zip).hexdigest == sha
  end
  zip
end

namespace :native do
  NATIVE_GEMS.each do |platform, (asset, rid)|
    desc "Build the #{platform} gem, with the rdlnative library, into pkg/"
    task platform do
      require 'rubygems/package'
      # A copy: load caches the spec, and each platform changes it.
      spec = Gem::Specification.load(FileList['*.gemspec'].first).dup
      # A pre-release gem may only ship the library it was pinned to.
      pinned = File.basename(native_zip(asset)).delete_suffix("-majorsilence-reporting-rdlnative-#{asset}.zip")
      unless spec.version.to_s.start_with?(pinned.sub('-', '.'))
        raise "gem #{spec.version} does not match rdlnative #{pinned}; run .github/scripts/pin-native.sh"
      end

      out   = File.expand_path('pkg')
      stage = File.expand_path(File.join('tmp', 'stage', platform))
      rm_rf stage
      mkdir_p [out, stage]
      spec.files.each do |f|
        mkdir_p File.join(stage, File.dirname(f)), verbose: false
        cp f, File.join(stage, f), verbose: false
      end
      native = File.join('lib', spec.name, 'native')
      mkdir_p File.join(stage, native)
      # -j: only the files of <rid>/publish itself, so no .dSYM bundles.
      sh 'unzip', '-q', '-j', native_zip(asset), "*#{rid}/publish/*", '-x', '*.dSYM/*', '*.dbg', '*.pdb',
         '-d', File.join(stage, native)

      spec.platform = Gem::Platform.new(platform)
      cd(stage) do
        spec.files += Dir[File.join(native, '*')].select { |f| File.file?(f) }
        Gem::Package.build(spec, false, false, File.join(out, "#{spec.full_name}.gem"))
      end
    end
  end

  desc 'Build every platform gem'
  task all: NATIVE_GEMS.keys
end
