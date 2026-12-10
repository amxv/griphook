import Foundation

/// The help text is the agent contract.
enum Help {
    static let main = """
    Griphook lets agents ask a human for credentials from the human's Bitwarden vault,
    and save new or changed passwords there.

    Usage:
      griphook search [QUERY]
      griphook ask -m REASON --item ITEM NAME[=FIELD]... [--item ITEM NAME...]
      griphook create -m REASON --name NAME [--username USER] [--url URL]... PASSWORD
      griphook update -m REASON --item ITEM [PASSWORD] [--with-old] [--username USER]
                      [--url URL]... [--remove-url HOST]...
      griphook delete -m REASON --item ITEM
      griphook timeout [DURATION]

      PASSWORD is --generate [GENERATOR OPTIONS] or --password-file FILE.

    Commands:
      search    List matching vault items: IDs, names, usernames, websites, folders
                and field names. Never secret values. No prompt.
      ask       Ask the human to release credentials. Opens a window and waits for
                their Touch ID, then prints the path of a private directory with
                one file per NAME.
      create    Ask the human to save a new login to the vault.
      update    Ask the human to change an existing login's password, username or
                autofill websites.
                Both show the change in a window and wait for Touch ID. When a
                password was set, they print the path of a private directory
                holding it.
      delete    Ask the human to move an item to Bitwarden's trash, where they can
                restore it for 30 days.
      timeout   Show or set how long delivered files live (default: 60s).

    Generator options (as in `bw generate`; default -uln --length 14):
      -u, --uppercase        -l, --lowercase        -n, --number
      -s, --special          --length N (5-128)     --ambiguous (avoid look-alikes)
      --minNumber N (0-9)    --minSpecial N (0-9)
      -p, --passphrase       --words N (3-20)       --separator C|space|empty
      -c, --capitalize       --includeNumber

    Example:
      griphook search github
      creds=$(griphook ask -m "Logging in to GitHub to rotate the deploy key for northwind/infra." \\
        --item 2f6c1b0e-... GITHUB_USERNAME GITHUB_PASSWORD)
      git credential approve <<EOF
      protocol=https
      host=github.com
      username=$(cat "$creds/GITHUB_USERNAME")
      password=$(cat "$creds/GITHUB_PASSWORD")
      EOF

    Never print, log or paste credential values. Read them from the files.
    Run `griphook create|update|delete --help` before changing the vault.

    For the human (agents: do not run these):
      griphook setup [--server URL] [--allow-password]
      griphook status
      griphook log [COUNT]
      griphook sync
      griphook reset

    Options:
      -h, --help      Show help (also: griphook ask|create|update|delete --help)
      -v, --version   Show version
    """

    static let ask = """
    Usage:
      griphook ask -m REASON --item ITEM NAME[=FIELD]... [--item ITEM NAME[=FIELD]...]

    Asks the human for credentials from items you picked with `griphook search`.
    A Griphook window shows your reason and exactly what you asked for, and the
    human approves with Touch ID. The command blocks until they approve or cancel.

    Arguments:
      -m, --message REASON  Required. One or two sentences on why you need it,
                            shown to the human verbatim. Say what you will do.
      -i, --item ITEM       An item ID from `griphook search`, or an exact item name
                            when only one item has it. Names after it come from it.
      NAME[=FIELD]          The file name to write. FIELD is one of password,
                            username, totp, notes, website or field:LABEL (a custom
                            field, as listed by search). Without =FIELD, Griphook
                            guesses from NAME: *USER*, *EMAIL* or *LOGIN* -> username,
                            *TOTP* or *OTP* -> totp, a matching custom field label,
                            else password.

    Output:
      stdout  Only the path of a private directory (mode 0700). It holds one file
              per NAME (mode 0600) containing exactly the value, no newline.
      stderr  "Received NAME (N chars)." lines. Never values.

    Exit codes:
      0  Delivered.
      1  Error: Griphook not set up, Bitwarden failed, item gone. Tell the human.
      2  Usage error, or the human cancelled. Do not retry a cancel unasked.

    Notes:
      - Usernames and website hosts need no Touch ID; asking only for them returns
        at once. You can also read them from `griphook search`.
      - The directory auto-deletes after the timeout (`griphook timeout`). Reuse
        the files until then instead of asking again.
      - A TOTP code is valid for about 30 seconds. Use its file immediately.
      - Never print, log or paste the values.

    Example:
      creds=$(griphook ask -m "Deploying the docs site needs the Cloudflare API token." \\
        --item "Cloudflare" CLOUDFLARE_API_TOKEN=field:API_TOKEN)
      CLOUDFLARE_API_TOKEN="$(cat "$creds/CLOUDFLARE_API_TOKEN")" wrangler deploy
    """

    static let create = """
    Usage:
      griphook create -m REASON --name NAME [--username USER] [--url URL]...
                      (--generate [GENERATOR OPTIONS] | --password-file FILE)

    Asks the human to save a new login item to their vault. A Griphook window shows
    your reason, the name, username, websites and where the password comes from,
    and the human approves with Touch ID. Nothing is saved until they approve.

    Arguments:
      -m, --message REASON   Required. Why you are saving it, shown verbatim.
      --name NAME            Required. The item name, for example "Netflix".
      --username USER        The login's username or email.
      --url URL              A website for the login. Repeatable.
      --generate             Have Bitwarden generate the password after approval.
                             Generator options imply --generate:
                               -u -l -n -s --length N --minNumber N --minSpecial N
                               --ambiguous, or -p --words N --separator C -c
                               --includeNumber. Default: -uln --length 14.
      --password-file FILE   Use the password in FILE (- for stdin), for example
                             one the website chose. One trailing newline is dropped.

    Output:
      stdout  The path of a private directory (mode 0700) with one file, password
              (mode 0600): the saved password, no newline.
      stderr  What was saved and the password length. Never the value.

    Exit codes: 0 saved, 1 error, 2 usage error or cancelled.

    Refuses when the vault already has a login with the same name and username;
    use `griphook update` for that item instead.

    Example (signing up for a new account):
      new=$(griphook create -m "Creating the Northwind staging account you asked for." \\
        --name "Northwind staging" --username mira@example.com \\
        --url https://staging.northwind.example --generate -ulns --length 24)
      # use "$new/password" in the sign-up form
    """

    static let update = """
    Usage:
      griphook update -m REASON --item ITEM
                      [--generate [GENERATOR OPTIONS] | --password-file FILE] [--with-old]
                      [--username USER] [--url URL]... [--remove-url HOST]...

    Asks the human to change an existing login item: its password, its username,
    its autofill websites, or any mix in one request. A Griphook window shows your
    reason, the item and each change, and the human approves with Touch ID.
    Bitwarden keeps a replaced password in the item's password history.

    Arguments:
      -m, --message REASON   Required. Why you are changing it, shown verbatim.
      -i, --item ITEM        Required. An item ID from `griphook search`, or an exact
                             item name when only one item has it.
      --generate             Set a new password generated by Bitwarden after
                             approval. Generator options imply --generate (see
                             `griphook create --help`). Default: -uln --length 14.
      --password-file FILE   Set the new password in FILE (- for stdin).
      --with-old             Also deliver the current password as old_password, for
                             a website's change-password form. Needs a new password.
      --username USER        Set the username.
      --url URL              Add an autofill website. Repeatable.
      --remove-url HOST      Remove the item's websites on HOST (as listed in
                             `hosts` by search). Repeatable. To replace a website,
                             remove the old host and add the new URL.

    Output:
      stdout  With a new password: the path of a private directory (mode 0700)
              holding password and, with --with-old, old_password (mode 0600, no
              newline). Without one: nothing.
      stderr  What changed and the password lengths. Never values.

    Exit codes: 0 changed, 1 error, 2 usage error or cancelled.

    Changing a website password: save the new one to the vault first, then change
    it on the website. If the website step fails, the old password is still in the
    item's password history, and the human can restore it.
      pw=$(griphook update -m "Rotating the GitHub password after the leak alert." \\
        --item 2f6c1b0e-... --with-old --generate -ulns --length 24)
      # fill the form from "$pw/old_password" and "$pw/password" right away;
      # the directory auto-deletes after the timeout.

    Changing the username and website:
      griphook update -m "The account moved to the new SSO domain." --item 2f6c1b0e-... \\
        --username mira@northwind.example --remove-url old.northwind.example \\
        --url https://sso.northwind.example
    """

    static let delete = """
    Usage:
      griphook delete -m REASON --item ITEM

    Asks the human to delete a vault item of any type. A Griphook window shows
    your reason and the item, and the human approves with Touch ID. The item moves
    to Bitwarden's trash, where the human can restore it for 30 days; Griphook
    never deletes permanently.

    Arguments:
      -m, --message REASON   Required. Why it should go, shown verbatim.
      -i, --item ITEM        Required. An item ID from `griphook search`, or an exact
                             item name when only one item has it.

    Output:
      stdout  Nothing.
      stderr  What was moved to the trash.

    Exit codes: 0 deleted, 1 error, 2 usage error or cancelled.

    Example:
      griphook delete -m "Removing the duplicate Northwind login; the other one has the current password." \\
        --item 2f6c1b0e-...
    """

    static let search = """
    Usage:
      griphook search [QUERY]

    Prints a JSON array of vault items whose name, username, website or folder
    contains every word of QUERY (all items when QUERY is empty). Each item has
    id, name, type, username, hosts, folder and fields: the FIELD names you can
    pass to `griphook ask`. No secret values, no prompt.

    The list comes from an index of the vault. If an item is missing, ask the
    human to run `griphook sync`.
    """

    static let timeout = """
    Usage:
      griphook timeout            Show the auto-delete timeout
      griphook timeout DURATION   Set it, for example 30s, 10m or 1h (10s to 24h)
    """

    static let setup = """
    Usage:
      griphook setup [--server URL] [--allow-password]

    For the human, in a terminal. Logs Griphook's own Bitwarden CLI session in,
    asks for the master password once in a Griphook window, seals it to this
    Mac's Secure Enclave, and indexes vault metadata.

    Options:
      --server URL       Use a self-hosted or EU Bitwarden server.
      --allow-password   Accept an Apple Watch or the Mac login password as well
                         as a fingerprint. The default is fingerprint only.
    """
}
