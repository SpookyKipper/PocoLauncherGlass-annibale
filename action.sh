#!/system/bin/sh
MODDIR=${0%/*}
sh "$MODDIR/ctl.sh" apply
echo "--- stato ---"
sh "$MODDIR/ctl.sh" status
echo "--- log ---"
sh "$MODDIR/ctl.sh" log | tail -n 10
