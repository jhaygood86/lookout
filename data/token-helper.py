#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Justin Haygood
"""A token for exactly one account and tenant, which `az account get-access-token` cannot be asked for.

Run with the Python of the Azure CLI's environment, whose sign-in library and token cache files these are.

    token-helper.py accounts DIR...
    token-helper.py token ACCOUNT TENANT ado|arm DIR...

DIR is a folder like ~/.azure. Prints JSON; on failure {"error": CODE} and exit status 1.
"""
import json
import os
import sys
import tempfile

CLIENT = "04b07795-8ddb-461a-bbee-02f9e1bf7b46"  # the Azure CLI's, whose cache this is
SCOPES = {
    "ado": ["499b84ac-1321-427f-aa17-267ca6975798/.default"],
    "arm": ["https://management.azure.com/.default"],
}


def fail(code):
    print(json.dumps({"error": code}))
    sys.exit(1)


def load(msal, directory):
    path = os.path.join(directory, "msal_token_cache.json")
    cache = msal.SerializableTokenCache()
    try:
        with open(path, encoding="utf-8-sig") as handle:
            cache.deserialize(handle.read())
    except (OSError, ValueError):
        return None, path
    return cache, path


def save(cache, path):
    if not cache.has_state_changed:
        return
    handle, temporary = tempfile.mkstemp(dir=os.path.dirname(path))  # private to this user
    with os.fdopen(handle, "w", encoding="utf-8") as out:
        out.write(cache.serialize())
    os.replace(temporary, path)


def application(msal, tenant, cache):
    return msal.PublicClientApplication(
        CLIENT, authority="https://login.microsoftonline.com/" + tenant, token_cache=cache)


def main(argv):
    import msal

    if argv[:1] == ["accounts"]:
        found = {}
        for directory in argv[1:]:
            cache, _ = load(msal, directory)
            if cache is None:
                continue
            for account in application(msal, "organizations", cache).get_accounts():
                found.setdefault(account["username"].lower(),
                                 {"username": account["username"], "tenant": account.get("realm", "")})
        print(json.dumps(list(found.values())))
        return

    if argv[:1] != ["token"] or len(argv) < 5 or argv[3] not in SCOPES:
        fail("usage")
    username, tenant, resource, directories = argv[1], argv[2], argv[3], argv[4:]
    error = "no-account"
    for directory in directories:
        cache, path = load(msal, directory)
        if cache is None:
            continue
        app = application(msal, tenant, cache)
        accounts = app.get_accounts(username=username)
        if not accounts:
            continue
        result = app.acquire_token_silent_with_error(SCOPES[resource], account=accounts[0])
        save(cache, path)
        if result and "access_token" in result:
            print(json.dumps({"token": result["access_token"], "expires": int(result.get("expires_in", 0))}))
            return
        # Another folder may hold a newer sign-in of the same account
        error = (result or {}).get("error", "interaction_required")
    fail(error)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except SystemExit:
        raise
    except Exception as error:  # the message can quote the request, so only its kind is told
        fail(type(error).__name__)
