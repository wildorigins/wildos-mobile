#!/bin/sh
# Mobian's zz-qcom-bootimg rebuilds the boot image from /boot and writes it
# over the boot partition. Ours is signed and only comes from an update (or,
# during bring-up, from a fresh flash), so the hook is diverted away.
# droid-juicer runs it by path after copying the firmware and fails if
# nothing is there, which also skips its reboot into the new firmware, so a
# stub that does nothing takes its place.
set -e
hook=/etc/kernel/postinst.d/zz-qcom-bootimg
dpkg-divert --local --rename --divert "$hook.wildos-off" --add "$hook"
cat > "$hook" <<'EOF'
#!/bin/sh
# Wild OS: the boot image is signed and only comes from an update.
exit 0
EOF
chmod 0755 "$hook"
# Mobian's USB gadget would fight our bridge for the one device controller.
systemctl mask mobile-usb-gadget.service
