#!/usr/bin/python3
# Setup's time zone: from the mobile network, then the Wi-Fi country, then
# the regional format; never a guess from nothing. Needs tzdata's zone.tab.
import importlib.machinery
import importlib.util
import os
import sys
import tempfile

here = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("wild_timezone", os.path.join(here, "..", "helper", "wild-timezone"))
spec = importlib.util.spec_from_loader("wild_timezone", loader)
tz = importlib.util.module_from_spec(spec)
loader.exec_module(tz)

zones = tz.zones_by_country()
providers = """<?xml version="1.0"?>
<serviceproviders format="2.0">
 <country code="gb"><provider><name>EE</name><gsm><network-id mcc="234" mnc="30"/></gsm></provider></country>
 <country code="fr"><provider><name>Orange</name><gsm><network-id mcc="208" mnc="01"/></gsm></provider></country>
 <country code="us"><provider><name>T</name><gsm><network-id mcc="310" mnc="260"/></gsm></provider></country>
</serviceproviders>
"""
with tempfile.NamedTemporaryFile("w", suffix=".xml", delete=False) as f:
    f.write(providers)
mccs = tz.mcc_countries(f.name)
os.unlink(f.name)

# What the audited 6T's iw showed: one access point, the connected one, GB.
scan_gb = "BSS a4:ce:da:07:73:10(on wlan0) -- associated\n\tCountry: GB\tEnvironment: Indoor/Outdoor\n"
scan_mixed = ("BSS 11:11:11:11:11:11(on wlan0)\n\tCountry: FR\tEnvironment: Indoor/Outdoor\n"
              "BSS 22:22:22:22:22:22(on wlan0)\n\tCountry: DE\tEnvironment: Indoor/Outdoor\n"
              "BSS 33:33:33:33:33:33(on wlan0)\n\tCountry: DE\tEnvironment: Indoor/Outdoor\n"
              "BSS 44:44:44:44:44:44(on wlan0)\n\tCountry: 00\tEnvironment: Indoor/Outdoor\n")

cases = [
    ("fresh 6T in the UK, Wi-Fi only, language left alone",
     ("", "Etc/UTC", "", scan_gb), ("Europe/London", "wifi")),
    ("UK network beats a French regional format",
     ("fr_FR.UTF-8", "Etc/UTC", "23430", ""), ("Europe/London", "network")),
    ("mobile network beats Wi-Fi",
     ("", "Etc/UTC", "20801", scan_gb), ("Europe/Paris", "network")),
    ("most access points say DE",
     ("", "Etc/UTC", "", scan_mixed), ("Europe/Berlin", "wifi")),
    ("regional format when nothing else",
     ("en_GB.UTF-8", "Etc/UTC", "", ""), ("Europe/London", "region")),
    ("US network: the main zone, not the first in zone.tab",
     ("", "Etc/UTC", "310260", ""), ("America/New_York", "network")),
    ("US network keeps a US zone already set",
     ("", "America/Denver", "310260", ""), ("America/Denver", "network")),
    ("Australian format: Sydney, not Lord Howe",
     ("en_AU.UTF-8", "Etc/UTC", "", ""), ("Australia/Sydney", "region")),
    ("nothing to go on leaves the zone alone",
     ("C.UTF-8", "Etc/UTC", "", ""), ("", "")),
    ("unknown MCC falls through to Wi-Fi",
     ("", "Etc/UTC", "99999", scan_gb), ("Europe/London", "wifi")),
]
fail = 0
for name, (locale, current, operator, scan), want in cases:
    got = tz.guess(locale, current, zones, operator, scan, mccs)
    ok = got == want
    fail += 0 if ok else 1
    print(("ok" if ok else "not ok") + f": {name} -> {got}" + ("" if ok else f", want {want}"))

for country, zone in tz.MAIN_ZONE.items():
    if zone not in zones.get(country, []):
        print(f"not ok: MAIN_ZONE {country} {zone} is not in zone.tab")
        fail += 1

print("FAIL time zone" if fail else "PASS time zone")
sys.exit(1 if fail else 0)
