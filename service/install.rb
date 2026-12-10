require 'cgi'
require 'fileutils'
require 'open3'
require 'tempfile'
require 'tmpdir'

class SyrcServiceInstaller
    def initialize(repo, platform: RUBY_PLATFORM, home: Dir.home)
        @repo = repo
        @files = File.join(repo, 'service')
        @home = home
        @platform = case platform
                    when /linux/ then :linux
                    when /darwin/ then :mac
                    when /mswin|mingw/ then :windows
                    else abort "Unsupported platform #{platform}"
                    end
        @root = case @platform
                when :linux then File.join(home, '.local', 'share', 'syrc')
                when :mac then File.join(home, 'Library', 'Application Support', 'SYRC')
                when :windows then File.join(ENV.fetch('LOCALAPPDATA'), 'SYRC')
                end
        @source = File.join(@root, 'source')
        @state = File.join(@root, 'state')
    end

    def install
        @git = executable('git')
        @zig = executable('zig')
        @manager = case @platform
                   when :linux then executable('systemctl')
                   when :mac then executable('launchctl')
                   when :windows
                       File.join(ENV.fetch('SystemRoot'), 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
                   end
        FileUtils.mkdir_p(@state)
        prepare_source

        # Build before stopping an existing service. Publish only after its executable is idle.
        Dir.mktmpdir('install-', @state) do |staging|
            run({'ZIG_GLOBAL_CACHE_DIR' => File.join(@state, 'zig-cache')},
                @zig, 'build', '--prefix', staging, '-Doptimize=ReleaseSafe', chdir: @source)
            stop_job
            binary = @platform == :windows ? 'syrc.exe' : 'syrc'
            FileUtils.mkdir_p(File.join(@state, 'bin'))
            File.rename(File.join(staging, 'bin', binary), File.join(@state, 'bin', binary))
            script = @platform == :windows ? 'supervise.ps1' : 'supervise.sh'
            write_file(File.join(@root, script), File.binread(File.join(@files, script)))
            start_job
        end
        puts "SYRC service installed in #{@root}"
    end

    private

    def executable(name)
        filename = @platform == :windows ? "#{name}.exe" : name
        ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).each do |directory|
            path = File.expand_path(filename, directory.delete_prefix('"').delete_suffix('"'))
            return path if File.file?(path) && File.executable?(path)
        end
        abort "#{filename} was not found on PATH"
    end

    def run(*args, **options)
        abort "Command failed: #{args.grep(String).join(' ')}" unless system(*args, **options)
    end

    def git_value(dir, *args)
        output, status = Open3.capture2(@git, '-C', dir, *args)
        abort "Git #{args.join(' ')} failed in #{dir}" unless status.success?
        output.chomp
    end

    def prepare_source
        branch = git_value(@repo, 'symbolic-ref', '--short', 'HEAD')
        remote = git_value(@repo, 'config', '--get', "branch.#{branch}.remote")
        merge = git_value(@repo, 'config', '--get', "branch.#{branch}.merge")
        url = remote == '.' ? @repo : git_value(@repo, 'remote', 'get-url', remote)
        relative_url = File.expand_path(url, @repo)
        url = relative_url if File.exist?(relative_url)

        if File.directory?(File.join(@source, '.git'))
            changes = git_value(@source, 'status', '--porcelain', '--untracked-files=no')
            abort "The service checkout has tracked changes in #{@source}" unless changes.empty?
            service_branch = git_value(@source, 'symbolic-ref', '--short', 'HEAD')
            unless File.identical?(@source, @repo)
                run(@git, '-C', @source, 'fetch', '--no-tags', @repo, 'HEAD')
                run(@git, '-C', @source, 'merge', '--ff-only', 'FETCH_HEAD')
            end
            configure_upstream(@source, service_branch, url, merge)
        else
            if File.exist?(@source)
                abort "Expected a Git checkout or empty directory at #{@source}" unless File.directory?(@source) && Dir.empty?(@source)
                Dir.rmdir(@source)
            end
            Dir.mktmpdir('checkout-', @root) do |staging|
                checkout = File.join(staging, 'source')
                run(@git, 'clone', '--no-hardlinks', '--single-branch', '--branch', branch, '--', @repo, checkout)
                configure_upstream(checkout, branch, url, merge)
                File.rename(checkout, @source)
            end
        end
    end

    def configure_upstream(checkout, branch, url, merge)
        run(@git, '-C', checkout, 'remote', 'set-url', 'origin', url)
        run(@git, '-C', checkout, 'config', 'remote.origin.fetch', '+refs/heads/*:refs/remotes/origin/*')
        run(@git, '-C', checkout, 'config', "branch.#{branch}.remote", 'origin')
        run(@git, '-C', checkout, 'config', "branch.#{branch}.merge", merge)
    end

    def unit_path
        File.join(ENV.fetch('XDG_CONFIG_HOME', File.join(@home, '.config')), 'systemd', 'user', 'syrc.service')
    end

    def plist_path
        File.join(@home, 'Library', 'LaunchAgents', 'com.syrc.server.plist')
    end

    def mac_domain
        "gui/#{Process.uid}"
    end

    def windows_job(operation)
        run(@manager, '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned',
            '-File', File.join(@files, 'register.ps1'), '-Operation', operation,
            '-Root', @root, '-ZigExe', @zig, '-GitExe', @git)
    end

    def stop_job
        case @platform
        when :linux
            state, status = Open3.capture2(@manager, '--user', 'show', '-p', 'LoadState', '--value', 'syrc.service')
            return if state.strip == 'not-found'
            abort 'Could not query the user systemd instance' unless status.success?
            run(@manager, '--user', 'stop', 'syrc.service')
        when :mac
            service = "#{mac_domain}/com.syrc.server"
            if system(@manager, 'print', service, out: File::NULL, err: File::NULL)
                run(@manager, 'bootout', service)
            end
        when :windows
            windows_job('Stop')
        end
    end

    def start_job
        command = ['/bin/sh', File.join(@root, 'supervise.sh'), @source, @state, @zig, '1357', '127.0.0.1', @git]
        case @platform
        when :linux
            # systemd expands percent specifiers and dollar variables in ExecStart.
            escaped = command.map do |arg|
                '"' + arg.gsub(/[\\"%$]/) { |char| {'%' => '%%', '$' => '$$'}.fetch(char) { "\\#{char}" } } + '"'
            end.join(' ')
            write_config(unit_path, 'syrc.service', '__COMMAND__' => escaped)
            run(@manager, '--user', 'daemon-reload')
            run(@manager, '--user', 'enable', '--now', 'syrc.service')
        when :mac
            arguments = command.map { |arg| "        <string>#{CGI.escapeHTML(arg)}</string>" }.join("\n")
            log = CGI.escapeHTML(File.join(@root, 'server.log'))
            write_config(plist_path, 'com.syrc.server.plist', '__ARGUMENTS__' => arguments, '__LOG__' => log)
            run(@manager, 'enable', "#{mac_domain}/com.syrc.server")
            run(@manager, 'bootstrap', mac_domain, plist_path)
        when :windows
            windows_job('Start')
        end
    end

    def write_config(path, template, replacements)
        content = File.read(File.join(@files, template)).gsub(/__[A-Z]+__/) { |token| replacements.fetch(token) }
        write_file(path, content)
    end

    def write_file(path, content)
        directory = File.dirname(path)
        FileUtils.mkdir_p(directory)
        Tempfile.create('syrc-', directory) do |file|
            file.binmode
            file.write(content)
            file.close
            File.rename(file.path, path)
        end
    end
end
