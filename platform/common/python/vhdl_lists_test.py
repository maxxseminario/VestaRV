#!/usr/bin/env python3
'''VestaRV: vhdl_lists.oneNamePerLine splits name lists and changes nothing else.'''

import unittest

from vhdl_lists import oneNamePerLine


class OneNamePerLine(unittest.TestCase):
	def test_objects(self):
		text = "    signal a, bcd : t := (others => '0');\n    signal e  : u;\n"
		want = ("    signal a   : t := (others => '0');\n    signal bcd : t := (others => '0');\n"
			"    signal e   : u;\n")
		self.assertEqual(oneNamePerLine(text), want)
		self.assertEqual(oneNamePerLine(want), want)

	def test_parameters(self):
		text = 'function f (\n    x,\n    yz : slv(1 downto 0)) return t is\n'
		self.assertEqual(oneNamePerLine(text),
			'function f (\n    x  : slv(1 downto 0);\n    yz : slv(1 downto 0)) return t is\n')

	def test_a_comment_ends_a_run(self):
		text = 'signal a, b : t;\n-- Next\nsignal cde : t;'
		self.assertEqual(oneNamePerLine(text), 'signal a : t;\nsignal b : t;\n-- Next\nsignal cde : t;')

	def test_the_rest_stays(self):
		text = ('signal x   : t;\nsignal long : t;\nu0: entity work.e\n    port map (\n        a => b,\n        c => d\n'
			'    );\nattribute k of a, b : signal is "x, y : z";\nx, y := z;\n')
		self.assertEqual(oneNamePerLine(text), text)


if __name__ == '__main__':
	unittest.main()
