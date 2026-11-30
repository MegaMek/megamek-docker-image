#!/bin/bash
# Give a MegaMek server's /backup/ saves listing the megamek.org look.
# Run it as the megamek user, after save-backup.sh:   bash saves-page.sh
# Safe to run again. Download links stay the same: https://<server>/backup/<file>.

SITE_FILE=/etc/nginx/sites-available/megamek-backup
SNIPPET=/etc/nginx/snippets/megamek-saves.conf
PAGE_DIR=/srv/megamek/www

if [ ! -f "$SITE_FILE" ]; then
    echo "STOPPED: $SITE_FILE is missing. Run save-backup.sh first. Nothing was changed."
    exit 1
fi

echo "== 1. Write the saves page"
sudo mkdir -p "$PAGE_DIR"
sudo tee "$PAGE_DIR/saves.html" >/dev/null <<'HTML'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Saved Games - MegaMek</title>
  <link rel="icon" href="https://megamek.org/assets/images/site/icons/favicon.png">
  <link href="https://cdn.jsdelivr.net/npm/bootstrap@5.3.5/dist/css/bootstrap.min.css" rel="stylesheet"
    integrity="sha384-SgOJa3DmI69IUzQ2PVdRZhwQ+dy64/BUtbMJw1MZ8t5HZApcHrRKUc4W0kG879m7" crossorigin="anonymous">
  <link href="https://megamek.org/assets/css/mmsite.css" rel="stylesheet">
  <script>
    if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) {
      document.documentElement.setAttribute('data-theme', 'dark');
    }
  </script>
  <style>
    .container.top { padding: 1.5rem 2rem 2rem; }
    .saves-intro { text-align: center; margin-bottom: 1.25rem; }
    .saves-path { font-family: monospace; margin-bottom: 0.75rem; }
    .saves-table td.size, .saves-table th.size { text-align: right; white-space: nowrap; }
    .saves-table td.date { white-space: nowrap; }
    .saves-empty { text-align: center; padding: 1.5rem; }
  </style>
</head>
<body>
  <header>
    <nav class="navbar transparent navbar-expand-lg fixed-top">
      <div class="container">
        <a class="navbar-brand" href="https://megamek.org/">
          <img src="https://megamek.org/assets/images/site/icons/mm_word_logo.png" height="35" alt="MegaMek Logo">
        </a>
        <div class="navbar-nav me-auto">
          <a class="nav-item nav-link" href="https://megamek.org/dedicated-servers/">Dedicated Servers</a>
        </div>
      </div>
    </nav>
  </header>
  <main role="main">
    <div class="container top">
      <h1>Saved Games</h1>
      <p class="saves-intro">
        Games saved with <code>/save</code> on <strong id="server-name"></strong>.
        Load one with <code>/load &lt;name&gt;</code> on this server, or download it to open in MegaMek.
        Saves older than 30 days, and saves from earlier MegaMek versions, are in <code>archive</code>.
        Saves are deleted once they are 90 days old.
      </p>
      <div class="saves-path" id="saves-path"></div>
      <table class="table table-sm table-striped server-table saves-table">
        <thead><tr><th>Name</th><th>Saved (UTC)</th><th class="size">Size</th></tr></thead>
        <tbody id="saves-rows"></tbody>
      </table>
      <p class="saves-empty" id="saves-empty" hidden>No saved games here yet.</p>
    </div>
  </main>
  <footer>
    <div class="container footer">
      <div class="row">
        <div class="col">&copy; <span id="year"></span> MegaMek</div>
        <div class="col text-end"><a class="footer-link" href="https://megamek.org/">megamek.org</a></div>
      </div>
    </div>
  </footer>
  <script>
    (function () {
      var prefix = '/backup';
      var subPath = location.pathname.substring(prefix.length) || '/';
      document.getElementById('server-name').textContent = location.hostname;
      document.getElementById('year').textContent = new Date().getFullYear();

      function addCell(row, className, child) {
        var cell = document.createElement('td');
        if (className) { cell.className = className; }
        if (typeof child === 'string') { cell.textContent = child; } else { cell.appendChild(child); }
        row.appendChild(cell);
      }
      function formatSize(bytes) {
        if (bytes === undefined) { return ''; }
        if (bytes < 1024) { return bytes + ' B'; }
        if (bytes < 1048576) { return Math.round(bytes / 1024) + ' KB'; }
        return (bytes / 1048576).toFixed(1) + ' MB';
      }
      function formatDate(text) {
        var date = new Date(text);
        return isNaN(date) ? '' : date.toISOString().substring(0, 16).replace('T', ' ');
      }

      // Breadcrumb: backup / archive / MegaMek-0.51.00
      var pathBox = document.getElementById('saves-path');
      // A malformed address (say /backup/%E0/) must not blank the page; show it as typed instead.
      function safeDecode(text) {
        try { return decodeURIComponent(text); } catch (error) { return text; }
      }
      var parts = subPath.split('/').filter(function (part) { return part.length > 0; });
      var crumbLink = document.createElement('a');
      crumbLink.href = prefix + '/';
      crumbLink.textContent = 'backup';
      pathBox.appendChild(crumbLink);
      var built = prefix + '/';
      parts.forEach(function (part) {
        built += encodeURIComponent(safeDecode(part)) + '/';
        pathBox.appendChild(document.createTextNode(' / '));
        var link = document.createElement('a');
        link.href = built;
        link.textContent = safeDecode(part);
        pathBox.appendChild(link);
      });

      fetch('/backup-list' + subPath).then(function (response) {
        if (!response.ok) { throw new Error(response.status); }
        return response.json();
      }).then(function (entries) {
        entries.sort(function (first, second) {
          if (first.type !== second.type) { return first.type === 'directory' ? -1 : 1; }
          return new Date(second.mtime) - new Date(first.mtime);
        });
        var rows = document.getElementById('saves-rows');
        if (parts.length > 0) {
          var upRow = document.createElement('tr');
          var upLink = document.createElement('a');
          upLink.href = '../';
          upLink.textContent = '.. (up one folder)';
          addCell(upRow, '', upLink); addCell(upRow, 'date', ''); addCell(upRow, 'size', '');
          rows.appendChild(upRow);
        }
        entries.forEach(function (entry) {
          var row = document.createElement('tr');
          var link = document.createElement('a');
          var isFolder = entry.type === 'directory';
          link.href = encodeURIComponent(entry.name) + (isFolder ? '/' : '');
          link.textContent = entry.name + (isFolder ? '/' : '');
          if (!isFolder) { link.setAttribute('download', entry.name); }
          addCell(row, '', link);
          addCell(row, 'date', formatDate(entry.mtime));
          addCell(row, 'size', isFolder ? '' : formatSize(entry.size));
          rows.appendChild(row);
        });
        document.getElementById('saves-empty').hidden = entries.length > 0;
      }).catch(function () {
        var empty = document.getElementById('saves-empty');
        empty.textContent = 'This folder could not be listed.';
        empty.hidden = false;
      });
    })();
  </script>
</body>
</html>
HTML
sudo chmod 755 "$PAGE_DIR"
sudo chmod 644 "$PAGE_DIR/saves.html"

echo "== 2. Write the nginx rules for /backup/"
sudo tee "$SNIPPET" >/dev/null <<'NGINX'
# Folder addresses (ending in /) show the styled page; it reads the list from /backup-list/.
location ~ ^/backup/(.*/)?$ {
    root /srv/megamek/www;
    try_files /saves.html =404;
    add_header Cache-Control "no-cache";
}

# Save files download as they are.
location /backup/ {
    alias /srv/megamek/savegames/;
    default_type application/octet-stream;
}

# The folder list as JSON, for the page.
location /backup-list/ {
    alias /srv/megamek/savegames/;
    autoindex on;
    autoindex_format json;
}
NGINX

echo "== 3. Point the site at the new rules (HTTPS settings are left alone)"
# A fresh copy each run, so a failed run puts back exactly what was there before it.
BACKUP_COPY="$SITE_FILE.before-saves-page.$(date +%Y%m%d-%H%M%S)"
sudo cp "$SITE_FILE" "$BACKUP_COPY"
sudo python3 - "$SITE_FILE" <<'PY'
import re, sys
path = sys.argv[1]
text = open(path).read()
if 'snippets/megamek-saves.conf' in text:
    print('   already using the new rules')
    sys.exit(0)
pattern = re.compile(r'\n[ \t]*location /backup/ \{.*?\n[ \t]*\}[ \t]*\n', re.S)
if len(pattern.findall(text)) != 1:
    print('STOPPED: could not find exactly one "location /backup/" block')
    sys.exit(1)
text = pattern.sub('\n    include snippets/megamek-saves.conf;\n', text)
open(path, 'w').write(text)
print('   switched to the new rules')
PY
if [ $? -ne 0 ]; then
    echo "STOPPED: the site file was not changed."
    exit 1
fi

if sudo nginx -t; then
    sudo systemctl reload nginx
    echo "== Done. Open https://<this server's name>/backup/ and refresh it."
else
    echo "nginx did not accept the change, so the old settings are being put back."
    sudo cp "$BACKUP_COPY" "$SITE_FILE"
    sudo nginx -t && sudo systemctl reload nginx
    exit 1
fi
