app_id = 'io.github.jhaygood86.lookout'

foreach size : ['16', '24', '32', '48', '64', '128']
    install_data('icons' / size + '.svg',
        install_dir: get_option('datadir') / 'icons' / 'hicolor' / size + 'x' + size / 'apps',
        rename: app_id + '.svg')
endforeach

install_data('icons/symbolic/lookout-github-symbolic.svg', 'icons/symbolic/lookout-azure-symbolic.svg',
    install_dir: get_option('datadir') / 'icons' / 'hicolor' / 'symbolic' / 'apps')

install_data(app_id + '.desktop', install_dir: get_option('datadir') / 'applications')
# Clicking a notification starts the app again when it has gone
configure_file(input: app_id + '.service.in', output: app_id + '.service',
    configuration: {'bindir': get_option('prefix') / get_option('bindir')},
    install_dir: get_option('datadir') / 'dbus-1' / 'services')
install_data(app_id + '.metainfo.xml', install_dir: get_option('datadir') / 'metainfo')
install_data('policy.ini', install_dir: get_option('datadir') / 'orbylis-service')
