plug_files = files(
    'PairDialog.vala',
    'Plug.vala',
    'MainView.vala',
    'DeviceRow.vala',
    'Services/Agent.vala',
    'Services/Manager.vala',
    'Services/Device.vala',
    'Services/Adapter.vala'
)

switchboard_dep = dependency('orbylissettings')
switchboard_plugsdir = switchboard_dep.get_pkgconfig_variable('plugsdir', define_variable: ['libdir', libdir])

plug_deps = [
    dependency('libadwaita-1', version: '>=1.4.0'),
    dependency('glib-2.0'),
    dependency('gio-2.0'),
    dependency('gobject-2.0'),
    dependency('granite-9', version: '>=9.0.0'),
    dependency('gtk4'),
    meson.get_compiler('vala').find_library('posix'),
    switchboard_dep
]

shared_module(
    meson.project_name(),
    plug_files,
    config_file,
    dependencies: plug_deps,
    install: true,
    install_dir : join_paths(switchboard_plugsdir, 'network')
)
