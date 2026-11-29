#!/usr/bin/env python3
"""Mocked backend checks: no real system commands, network connections, or settings changes."""
import importlib.util, pathlib, plistlib, json, unittest
from unittest.mock import patch

spec=importlib.util.spec_from_file_location('dynamicbar_terminal',pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'terminal.py')
m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

class Tests(unittest.TestCase):
    def test_network(self):
        def cmd(argv,timeout=6):
            args=tuple(argv[1:])
            responses={('-n','get','default'):'   gateway: 192.168.1.1\n interface: en0',('getifaddr','en0'):'192.168.1.5',('--dns',):' nameserver[0] : 192.168.1.1\n nameserver[1] : 1.1.1.1\n nameserver[0] : 1.1.1.1',('-listallhardwareports',):'Hardware Port: Ethernet\nDevice: en1\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: xx',('-getairportpower','en0'):'Wi-Fi Power (en0): On',('-setairportpower','en0','off'):''}
            return responses[args].encode()
        with patch.object(m,'sys_command',side_effect=cmd) as p:
            data=m.system_dispatch(['network']); self.assertEqual(data['ip'],'192.168.1.5'); self.assertEqual(data['dns'],['192.168.1.1','1.1.1.1']); self.assertEqual(data['wifiState'],'On')
            self.assertIn('error',m.system_dispatch(['wifi','en1','Off']))
            self.assertFalse(any('-setairportpower' in c.args[0] for c in p.call_args_list))
            self.assertIn('message',m.system_dispatch(['wifi','en0','Off']))
    def test_battery(self):
        def cmd(argv,timeout=6):
            if argv[0].endswith('pmset'): return b"Now drawing from 'Battery Power'\n -InternalBattery 80%; discharging; 3:00 remaining"
            return plistlib.dumps([{'CycleCount':200,'AppleRawMaxCapacity':4500,'DesignCapacity':5000,'Amperage':-1000,'Voltage':12000}])
        with patch.object(m,'sys_command',side_effect=cmd):
            data=m.system_dispatch(['power']); self.assertEqual(data['percent'],80); self.assertEqual(data['cycles'],200); self.assertEqual(data['capacityEstimate'],90); self.assertEqual(data['watts'],-12)
    def test_storage(self):
        text=b'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/disk1s1 100000 80000 20000 80% /\n/dev/disk1s2 100000 50000 50000 50% /System/Volumes/Data\n/dev/disk2s1 200000 10000 190000 5% /Volumes/Test Disk\nserver:/share 200000 10000 190000 5% /Volumes/Remote'
        with patch.object(m,'sys_command',return_value=text) as p:
            rows=m.system_dispatch(['storage'])['rows']; self.assertEqual(len(rows),3); self.assertEqual(rows[1]['name'],'Test Disk'); self.assertEqual(rows[1]['free'],190000*1024)
            for args in [['unmount','/System/Volumes/Data','/dev/disk1s2'],['unmount','/Volumes/Test Disk','/dev/disk9'],['unmount','/Volumes/Remote','server:/share']]: self.assertIn('error',m.system_dispatch(args))
            self.assertFalse(any('unmount' in c.args[0] for c in p.call_args_list))
            self.assertIn('message',m.system_dispatch(['unmount','/Volumes/Test Disk','/dev/disk2s1']))
    def test_services(self):
        rows=[{'name':'redis','status':'started','user':'test'},{'name':'rootservice','status':'started','user':'root'}]
        with patch.object(m,'finder_tool',return_value='/opt/homebrew/bin/brew'),patch.object(m,'sys_command',return_value=json.dumps(rows).encode()) as p:
            self.assertEqual(m.system_dispatch(['services'])['rows'][0]['name'],'redis')
            for args in [['service','--all','stop'],['service','rootservice','stop'],['service','redis','delete']]: self.assertIn('error',m.system_dispatch(args))
            self.assertFalse(any('stop' in c.args[0] for c in p.call_args_list))
            self.assertIn('message',m.system_dispatch(['service','redis','restart']))
    def test_brightness(self):
        current=[50]
        def cmd(argv,timeout=6):
            if '-d' in argv: current[0]=round(100*float(argv[-1])); return b''
            return f'display 0: main, active, awake, online, built-in, ID 0x1\ndisplay 0: brightness {current[0]/100:.6f}\ndisplay 1: active, awake, online, external, ID 0x22'.encode()
        with patch.object(m,'finder_tool',return_value='/opt/homebrew/bin/brightness'),patch.object(m,'sys_command',side_effect=cmd) as p:
            self.assertEqual(m.system_dispatch(['brightness'])['rows'][0]['percent'],50)
            for args in [['brightness-set','0x22','60'],['brightness-set','0x1','0'],['brightness-set','0x1','101']]: self.assertIn('error',m.system_dispatch(args))
            self.assertFalse(any('-d' in c.args[0] for c in p.call_args_list))
            self.assertEqual(m.system_dispatch(['brightness-set','0x1','60'])['message'],'Brightness 60%')
        with patch.object(m,'finder_tool',return_value=None): self.assertFalse(m.system_dispatch(['brightness'])['available'])
    def test_unknown(self):
        self.assertIn('error',m.system_dispatch(['invalid']))
        self.assertIn('error',m.system_dispatch(['wifi','en0','bad']))

if __name__=='__main__': unittest.main(verbosity=2)
