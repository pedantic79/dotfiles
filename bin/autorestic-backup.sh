#!/usr/bin/bash
HOME=/home/dnn

# Copy the crontab into ~/.config, which the home-dir location backs up.
# A failed export is reported, and the backup keeps the previous copy.
crontab_copy=$HOME/.config/crontab/dnn
mkdir -p "${crontab_copy%/*}"
if crontab -l > "$crontab_copy.tmp"; then
   mv -f "$crontab_copy.tmp" "$crontab_copy"
else
   echo "crontab export failed; backing up the previous copy of $crontab_copy"
   rm -f "$crontab_copy.tmp"
fi

$HOME/bin/autorestic -c $HOME/.autorestic.yml --ci cron > /tmp/autorestic.$$.log 2>&1
if [[ $? -ne 0 ]]; then
   cat /tmp/autorestic.$$.log
fi
rm /tmp/autorestic.$$.log

# Check that every location now has a recent snapshot. `bin/fleet status` on
# the Mac reads the result from ~/.local/state/backups/problems.
$HOME/bin/autorestic-check-backups.py
