project('io.github.jhaygood86.lookout', 'vala', 'c', version: '1.4.1', meson_version: '>= 1.0', license: 'GPL-3.0-or-later')

vala_args = ['--target-glib', '2.80']
add_project_arguments('-DGETTEXT_PACKAGE="@0@"'.format(meson.project_name()), language: 'c')

glib_dep = dependency('glib-2.0', version: '>= 2.80')
gio_dep = dependency('gio-2.0')
gio_unix_dep = dependency('gio-unix-2.0')
gtk_dep = dependency('gtk4', version: '>= 4.14')
granite_dep = dependency('granite-9')
source_dep = dependency('gtksourceview-5')
gnome = import('gnome')
cc = meson.get_compiler('c')
m_dep = cc.find_library('m', required: false)

json_dep = dependency('json-glib-1.0')
soup_dep = dependency('libsoup-3.0')
posix_dep = meson.get_compiler('vala').find_library('posix')

core_deps = [glib_dep, gio_dep, gio_unix_dep, json_dep, soup_dep, posix_dep, m_dep]
core = static_library('lookout-core',
    files(
        'src/core/Agent.vala', 'src/core/AgentTasks.vala', 'src/core/Reviewer.vala', 'src/core/Reviews.vala',
        'src/core/AzureDevOps.vala', 'src/core/AzureLogin.vala', 'src/core/Checkouts.vala',
        'src/core/GitHub.vala', 'src/core/Json.vala', 'src/core/Models.vala', 'src/core/Paths.vala', 'src/core/Process.vala',
        'src/core/Runs.vala', 'src/core/Store.vala', 'src/core/Follow.vala', 'src/core/Tools.vala', 'src/core/Watcher.vala'
    ),
    dependencies: core_deps,
    pic: true,
    vala_args: vala_args)
core_dep = declare_dependency(link_with: core, include_directories: include_directories('.'), dependencies: core_deps)

ui_sources = files('src/ui/ReviewViews.vala', 'src/ui/Actions.vala', 'src/ui/FollowingView.vala', 'src/ui/PopoverView.vala')
# The review editor, with its highlighting schemes; only the app has it
editor_sources = [files('src/ui/ReviewEditor.vala'),
    gnome.compile_resources('styles', 'data/styles.gresource.xml', source_dir: 'data')]
portal_dep = dependency('libportal')
wingpanel_dep = dependency('orbylispanel')
indicators_dir = get_option('prefix') / get_option('libdir') / 'orbylispanel'

# One module per service, each shown by a panel of its own
foreach service : ['github', 'azure']
    shared_module('lookout-' + service,
        ui_sources, files('src/indicator/Indicator.vala', 'src/indicator/Modules.vala', 'src/indicator' / service + '.vala'),
        dependencies: [core_dep, gtk_dep, granite_dep, portal_dep, wingpanel_dep],
        vala_args: vala_args,
        install: true,
        install_dir: indicators_dir)
endforeach

executable('io.github.jhaygood86.lookout',
    ui_sources, editor_sources, files('src/app/Application.vala', 'src/app/FlatWindow.vala', 'src/app/ServicePage.vala'),
    dependencies: [core_dep, gtk_dep, granite_dep, portal_dep, source_dep],
    vala_args: vala_args,
    install: true)

executable('lookout-preview', ui_sources, editor_sources,
    files('src/app/FlatWindow.vala', 'src/app/ServicePage.vala', 'tools/Preview.vala'),
    dependencies: [core_dep, gtk_dep, granite_dep, source_dep],
    vala_args: vala_args,
    build_by_default: false)

executable('lookout-check', 'tools/Check.vala', dependencies: core_dep, vala_args: vala_args, build_by_default: false)

install_data('data/token-helper.py', install_dir: get_option('libexecdir') / 'lookout', install_mode: 'rwxr-xr-x')
subdir('data')
subdir('tests')
