require('fileutils')

task :default do
    sh 'rake -T'
end

desc 'Install'
task :install do
    gubg_bin_dir = File.join(ENV.fetch('gubg'), 'bin')
    # mode = :safe
    mode = :fast
    # mode = :debug

    m = { safe: :safe, fast: :fast }[mode]
    mode_str = m ? "--release=#{m}" : ''
    sh('clear')
    sh("zig build install #{mode_str} --prefix-exe-dir #{gubg_bin_dir} -freference-trace=10")
end

desc 'Run all UTs'
task :ut, %i[filter] do |_task, args|
    filter = (args[:filter] || '').split(':').map { |e| "-Dtest-filter=#{e}" } * ' '
    # sh('clear')
    sh("zig build test #{filter}")
end

desc('Clean')
task :clean do
    FileUtils.rm_rf('target')
    FileUtils.rm_rf('zig-out')
end

namespace :service do
    desc 'Install or reinstall the SYRC background service for the current user'
    task :install do
        require_relative 'service/install'
        SyrcServiceInstaller.new(__dir__).install
    end
end
