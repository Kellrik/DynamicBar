import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]

class ReleaseTests(unittest.TestCase):
    def test_no_vault_ui_or_backend(self):
        swift = (ROOT/'scripts/DynamicBar.swift').read_text()
        python = (ROOT/'scripts/terminal.py').read_text()
        for marker in ('drawVaultWorkspace', 'generateVaultPassword', 'vaultQueue', '.vault', 'vault-copy'):
            self.assertNotIn(marker, swift)
        self.assertNotIn('def vault_request', python)
        self.assertIn('gopass|password', python)  # retain secret history filter

    def test_preset_matches_plugin(self):
        data = json.loads((ROOT/'config/Dynamic Bar.bttpreset').read_text())
        trigger = data['BTTPresetContent'][0]['BTTTriggers'][0]
        self.assertEqual(trigger['BTTAdditionalConfiguration'], 'local.dynamicbar.foundation')
        self.assertEqual(trigger['BTTTriggerConfig']['BTTTBWidgetWidth'], 1000)
        self.assertEqual(len(data['BTTPresetContent']), 1)
        self.assertEqual(data['BTTPresetContent'][0]['BTTAppBundleIdentifier'], 'BT.G')
        self.assertEqual(len(data['BTTPresetContent'][0]['BTTTriggers']), 1)
        self.assertEqual(trigger['BTTTriggerClass'], 'BTTTriggerTypeTouchBar')
        self.assertFalse(trigger.get('BTTActionsToExecute'))
        self.assertIn(trigger['BTTAdditionalConfiguration'], (ROOT/'scripts/build-plugin.sh').read_text())

    def test_context_config_and_width(self):
        data = json.loads((ROOT/'config/contexts.json').read_text())
        self.assertEqual(data, {'default': 'dashboard', 'applications': {}})
        self.assertEqual(int((ROOT/'config/bar-width.txt').read_text()), 1000)

    def test_python_path(self):
        swift = (ROOT/'scripts/DynamicBar.swift').read_text()
        self.assertNotIn('Versions/3.14', swift)
        self.assertIn('venv/bin/python3', swift)
        self.assertNotIn('/Users/', swift)
