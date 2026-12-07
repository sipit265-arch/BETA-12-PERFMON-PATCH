# MOCK charger (logika saja): status & arus mengikuti battery_charging_enabled dan kabel
P=$FAKE/sys/class/power_supply; B=$P/battery; U=$P/usb
while true; do
  if [ "$(cat $U/present)" = "1" ]; then
     if [ "$(cat $B/battery_charging_enabled 2>/dev/null)" != "0" ]; then echo Charging > $B/status; echo 3000000 > $B/current_now
     else echo "Not charging" > $B/status; echo 0 > $B/current_now; fi
  else echo Discharging > $B/status; echo -500000 > $B/current_now; fi
  sleep 0.5
done
