import Foundation

/// The help text is the agent contract.
enum Help {
    static let main = """
    Griphook lets agents ask a human for credentials from the human's Bitwarden vault.

    Usage:
      griphook search [QUERY]
      griphook ask -m REASON --item ITEM NAME[=FIELD]... [--item ITEM NAME...]
      griphook timeout [DURATION]

    Commands:
      search    List matching vault items: IDs, names, usernames, websites, folders
                and field names. Never secret values. No prompt.
      ask       Ask the human to release credentials. Opens a window and waits for
                their Touch ID, then prints the path of a private directory with
                one file per NAME.
      timeout   Show or set how long delivered files live (default: 60s).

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

    For the human (agents: do not run these):
      griphook setup [--server URL] [--allow-password]
      griphook status
      griphook log [COUNT]
      griphook sync
      griphook reset

    Options:
      -h, --help      Show help (also: griphook ask --help)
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
