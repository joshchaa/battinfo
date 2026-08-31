# battinfo

macOS menu bar readout of live battery charging power against the adapter maximum, drawn as a stacked fraction.

## Install

```
brew tap joshchaa/tap
brew install battinfo
brew services start battinfo
```

## Menu

```
61W USB-C Power Adapter
In    37.6 W    From     45.2 W
V     11.85 V   A         3.17 A
Chg   45 %      Full in  120 min
Temp  30.8 C    Health   100 %
PD    20V 3.0A  Cyc      6
```

Copy diagnostics puts every field on the clipboard.

## Notes

Reads AppleSmartBattery from the IORegistry directly. One read per 5 seconds, roughly 250 us each. The menu is built only when opened.

PD is the negotiated USB-PD contract. If the adapter advertises a better profile than the one in use, a warning row appears, which usually means a cable or port limit.

Health is NominalChargeCapacity over DesignCapacity, the same ratio Apple reports as Maximum Capacity.

## Uninstall

```
brew services stop battinfo
brew uninstall battinfo
```

## License

MIT
