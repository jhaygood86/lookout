foreach name : ['core', 'github', 'azure', 'tools', 'review']
    test(name,
        executable(name + '-test', name.to_lower() + '-test.vala', 'Fixtures.vala',
            dependencies: core_dep, vala_args: vala_args),
        env: ['GIO_USE_PROXY_RESOLVER=dummy', 'GIO_USE_VFS=local'],
        timeout: 60)
endforeach

# Needs a display, and is skipped without one
test('ui',
    executable('ui-test', 'ui-test.vala', ui_sources,
        dependencies: [core_dep, gtk_dep, granite_dep], vala_args: vala_args),
    env: ['GIO_USE_VFS=local', 'GTK_A11Y=none'],
    timeout: 60)
