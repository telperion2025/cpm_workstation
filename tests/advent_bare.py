#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""advent_bare - bare-8080 battery for the ADVENT80.COM adventure game.

Assembles ADVENT80.COM from tools/adventcp.asm, runs it under a flat-memory
8080 harness with a minimal BDOS stub (console I/O via fns 2/9/10), feeds it
command lines, and asserts on the console transcript.

IMPORTANT (sandbox gotcha): never assign memory with bytearray slice
assignment (`mem[a:b] = data`) - this sandbox's Python corrupts
unrelated memory on slice assignment. Always use fill()/poke().
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)

from cpmw.i8080 import I8080                      # noqa: E402
from tools.asm80 import Assembler                  # noqa: E402

ADV_ASM = os.path.join(ROOT, "tools", "adventcp.asm")
BDOS_RET = 0xF000
CR, LF = 0x0D, 0x0A


def fill(mem, start, data):
    for i, v in enumerate(data):
        mem[(start + i) & 0xFFFF] = v & 0xFF


class FlatBus:
    def __init__(self):
        self.mem = bytearray(0x10000)
        self.out = bytearray()
        self.keys = []
        self.starved = False

    def read_mem(self, p):
        return self.mem[p & 0xFFFF]

    def write_mem(self, p, v):
        self.mem[p & 0xFFFF] = v & 0xFF

    def port_in(self, p):
        return 0

    def port_out(self, p, v):
        pass

    def poke(self, start, data):
        fill(self.mem, start, data)


class BDOS:
    """Minimal BDOS: fns 2, 9, 10 only. fn 10 echoes the line + CRLF."""

    def __init__(self, bus):
        self.bus = bus

    def call(self, cpu):
        fn = cpu.c
        bus = self.bus
        if fn == 2:                     # console output
            bus.out.append(cpu.e)
        elif fn == 9:                   # print string until '$'
            p = cpu.de
            while True:
                c = bus.mem[p & 0xFFFF]
                if c == 0x24:
                    break
                bus.out.append(c)
                p += 1
        elif fn == 10:                  # read console line
            line = []
            while bus.keys and bus.keys[0] != CR:
                line.append(bus.keys.pop(0))
            got_cr = bool(bus.keys)
            if bus.keys:
                bus.keys.pop(0)         # consume the CR
            if line or got_cr:
                bus.mem[0x0081] = len(line)
                fill(bus.mem, 0x0082, line)
                for c in line:          # echo
                    bus.out.append(c)
                bus.out.append(CR)
                bus.out.append(LF)
            else:
                # no pending input: behave like a blocking read that
                # returns an empty line (the game must not re-parse the
                # previous line), with no echo
                bus.mem[0x0081] = 0
            cpu.a = 0
        else:
            cpu.a = 0xFF
        return None


def run_cpu(cpu, bus, bdos, max_steps=2_000_000, starve=100):
    """Step until warm boot (pc==0), halt, starve or budget end.

    The game legitimately blocks on fn 10 when no key is pending (waiting
    at the prompt with an exhausted script); a long run of empty fn 10
    calls is treated as 'input starved' and stops cleanly.
    """
    cpu.halted = False
    steps = 0
    empty_polls = 0
    bus.starved = False
    while True:
        if cpu.pc == BDOS_RET:
            fn = cpu.c
            had_keys = bool(bus.keys)
            if had_keys:
                empty_polls = 0
            bdos.call(cpu)
            cpu.step()
            steps += 1
            if fn == 10 and not had_keys:
                empty_polls += 1
                if empty_polls > starve:
                    bus.starved = True
                    break
            continue
        if cpu.halted or cpu.pc == 0:
            break
        cpu.step()
        steps += 1
        if steps > max_steps:
            raise RuntimeError("runaway execution at pc=0x%04X" % cpu.pc)
    return steps


def build_advent80_com():
    asm = Assembler()
    asm.assemble(ADV_ASM, 0x0100)
    lo, flat = asm.flat()
    return flat


_IMAGE = None


def image():
    global _IMAGE
    if _IMAGE is None:
        _IMAGE = build_advent80_com()
    return _IMAGE


def run_game(script):
    """Run ADVENT80 with the command lines in `script`; return text."""
    bus = FlatBus()
    bus.poke(0x0005, bytes([0xC3, BDOS_RET & 0xFF, BDOS_RET >> 8]))
    bus.poke(BDOS_RET, b"\xC9")
    bus.poke(0x0100, image())
    cpu = I8080(bus)
    cpu.sp = 0xFF00
    cpu.pc = 0x0100
    keys = []
    for line in script:
        keys.extend(ord(c) for c in line)
        keys.append(CR)
    bus.keys = keys
    bdos = BDOS(bus)
    run_cpu(cpu, bus, bdos)
    return bytes(bus.out).decode("latin-1")


WALKTHROUGH = [
    "IN",
    "TAKE LAMP",
    "LIGHT LAMP",
    "TAKE KEYS",
    "OUT",
    "N",
    "TAKE CAGE",
    "N",
    "CATCH BIRD",
    "S",
    "S",
    "S",
    "D",
    "TAKE COINS",
    "D",
    "UNLOCK GRATE",
    "OPEN GRATE",
    "D",
    "N",
    "E",
    "TAKE GOLD",
    "W",
    "S",
    "S",
    "S",
    "TAKE DIAMONDS",
    "S",
    "TAKE SILVER",
    "E",
    "TAKE JEWELRY",
    "W",
    "N",
    "W",
    "E",
    "U",
    "U",
    "XYZZY",
    "IN",
    "DROP GOLD",
    "DROP DIAMONDS",
    "DROP SILVER",
    "DROP JEWELRY",
    "DROP COINS",
]


class AdventBattery(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.image = build_advent80_com()

    # ------------------------------------------------------------ opening
    def test_welcome_banner(self):
        t = run_game(["SCORE"])
        self.assertIn("Welcome to Adventure!!", t)
        self.assertIn("Somewhere nearby is Colossal Cave", t)

    def test_initial_room(self):
        t = run_game(["SCORE"])
        self.assertIn("You are standing at the end of a road", t)
        self.assertIn("small brick building", t)
        self.assertIn("> ", t)

    def test_prompt_repeats(self):
        t = run_game(["", "SCORE"])
        self.assertIn("\r\n> SCORE\r\n", t)

    def test_house_objects(self):
        t = run_game(["IN", "INVENTORY", "QUIT"])
        self.assertIn("You are inside a small brick well house", t)
        self.assertIn("There is a set of shiny brass keys here.", t)
        self.assertIn("There is a small brass lamp here.", t)
        self.assertIn("There is some tasty smoked food here.", t)
        self.assertIn("There is a small bottle of water here.", t)

    def test_cage_and_bird_locations(self):
        t = run_game(["N", "N", "QUIT"])
        self.assertIn("There is a sturdy wicker cage here.", t)
        self.assertIn("There is a cheerful little songbird here.", t)

    def test_plural_objects(self):
        t = run_game(["S", "D", "QUIT"])
        self.assertIn("There are a scattering of rare coins here.", t)

    # ------------------------------------------------------------ movement
    def test_move_blocked(self):
        t = run_game(["IN", "N"])
        self.assertIn("You can't go in that direction.", t)

    def test_forest_is_uniform(self):
        t = run_game(["E", "N", "E", "QUIT"])
        self.assertIn("The trees all look strangely alike", t)

    def test_valley_and_down(self):
        t = run_game(["S", "D", "QUIT"])
        self.assertIn("You are at the bottom of a 20-foot depression", t)

    def test_go_direction_noun(self):
        t = run_game(["GO NORTH", "QUIT"])
        self.assertIn("You are in a large forest", t)

    def test_go_where(self):
        t = run_game(["GO"])
        self.assertIn("Go where?", t)

    def test_look_rediscribe(self):
        t = run_game(["IN", "LOOK", "QUIT"])
        self.assertEqual(t.count("You are inside a small brick well house"), 2)

    # ------------------------------------------------------------ parser
    def test_take_the_article(self):
        t = run_game(["IN", "TAKE THE LAMP", "QUIT"])
        self.assertIn("Taken.", t)

    def test_lowercase_input(self):
        t = run_game(["in", "take lamp", "QUIT"])
        self.assertIn("Taken.", t)

    def test_unknown_verb(self):
        t = run_game(["FROB THE LAMP"])
        self.assertIn("I don't know how to do that.", t)

    def test_empty_line(self):
        t = run_game(["", "SCORE"])
        self.assertNotIn("I beg your pardon", t)

    def test_no_verb_word(self):
        t = run_game(["GARPLY"])
        self.assertIn("I don't know how to do that.", t)

    # ------------------------------------------------------------ take/drop
    def test_take_not_present(self):
        t = run_game(["TAKE LAMP"])
        self.assertIn("I see no a small brass lamp here.", t)

    def test_take_ridiculous(self):
        t = run_game(["TAKE NORTH"])
        self.assertIn("Don't be ridiculous.", t)

    def test_take_no_noun(self):
        t = run_game(["TAKE"])
        self.assertIn("What do you want to take?", t)

    def test_inventory(self):
        t = run_game(["IN", "TAKE LAMP", "INVENTORY", "QUIT"])
        self.assertIn("a small brass lamp", t.split("Taken.")[-1])

    def test_inventory_empty(self):
        t = run_game(["INVENTORY"])
        self.assertIn("You're not carrying anything.", t)

    def test_take_twice(self):
        t = run_game(["IN", "TAKE LAMP", "TAKE LAMP", "QUIT"])
        self.assertIn("You are already carrying it.", t)

    def test_drop_not_carried(self):
        t = run_game(["IN", "DROP LAMP"])
        self.assertIn("You aren't carrying it.", t)

    def test_drop_visible_again(self):
        t = run_game(["IN", "TAKE LAMP", "DROP LAMP", "LOOK", "QUIT"])
        tail = t.split("Dropped.")[-1]
        self.assertIn("There is a small brass lamp here.", tail)

    # ------------------------------------------------------------ bird/cage
    def test_catch_bird_no_cage(self):
        t = run_game(["N", "N", "CATCH BIRD"])
        self.assertIn("too quick for you", t)

    def test_catch_bird_with_cage(self):
        t = run_game(["N", "TAKE CAGE", "N", "CATCH BIRD", "INVENTORY", "QUIT"])
        self.assertIn("You catch the songbird and put it in the wicker cage.", t)
        self.assertIn("a cheerful little songbird", t.split("cage.")[-1])

    # ------------------------------------------------------------ grate
    def test_grate_desc_locked(self):
        t = run_game(["S", "D", "D", "QUIT"])
        self.assertIn("The steel grate is locked.", t)

    def test_grate_closed_gate(self):
        t = run_game(["S", "D", "D", "D"])
        self.assertIn("The grate is closed.", t)

    def test_unlock_needs_keys(self):
        t = run_game(["S", "D", "D", "UNLOCK GRATE"])
        self.assertIn("You don't have the keys!", t)

    def test_unlock_grate(self):
        t = run_game(["IN", "TAKE KEYS", "OUT", "S", "D", "D",
                      "UNLOCK GRATE", "LOOK", "QUIT"])
        self.assertIn("You unlock the grate with the brass keys.", t)
        self.assertIn("The grate is unlocked. You can open it.", t)

    def test_grate_open_and_descend(self):
        t = run_game(["IN", "TAKE KEYS", "TAKE LAMP", "LIGHT LAMP", "OUT",
                      "S", "D", "D", "UNLOCK GRATE", "OPEN GRATE", "LOOK",
                      "QUIT"])
        self.assertIn("You open the grate. You can see darkness below.", t)
        self.assertIn("The grate is open. You can see darkness below.", t)

    def test_open_locked_grate(self):
        t = run_game(["S", "D", "D", "OPEN GRATE"])
        self.assertIn("The grate is locked.", t)

    def test_unlock_elsewhere(self):
        t = run_game(["UNLOCK GRATE"])
        self.assertIn("There is no grate here.", t)

    # ------------------------------------------------------------ lamp/dark
    def test_lamp_not_carried(self):
        t = run_game(["LIGHT LAMP"])
        self.assertIn("You aren't carrying the lamp.", t)

    def test_lamp_on_off(self):
        t = run_game(["IN", "TAKE LAMP", "LIGHT LAMP", "EXTINGUISH",
                      "LIGHT LAMP", "OFF", "QUIT"])
        self.assertIn("Your lamp is now on.", t)
        self.assertIn("Your lamp is now off.", t)

    def test_dark_pitch(self):
        t = run_game(["IN", "TAKE KEYS", "OUT", "S", "D", "D",
                      "UNLOCK GRATE", "OPEN GRATE", "D", "QUIT"])
        self.assertIn("It is pitch dark.", t)

    def test_dark_pit_death(self):
        t = run_game(["IN", "TAKE KEYS", "OUT", "S", "D", "D",
                      "UNLOCK GRATE", "OPEN GRATE", "D", "S"])
        self.assertIn("fallen into a pit", t)
        self.assertIn("broken every bone", t)

    def test_cave_with_lamplight(self):
        t = run_game(["IN", "TAKE KEYS", "TAKE LAMP", "LIGHT LAMP", "OUT",
                      "S", "D", "D", "UNLOCK GRATE", "OPEN GRATE", "D", "QUIT"])
        self.assertIn("You are in a small chamber beneath a steel grate", t)

    # ------------------------------------------------------------ snake
    def test_snake_blocks(self):
        t = run_game(["IN", "TAKE KEYS", "TAKE LAMP", "LIGHT LAMP", "OUT",
                      "S", "D", "D", "UNLOCK GRATE", "OPEN GRATE", "D",
                      "S", "S"])
        self.assertIn("A huge green fierce snake bars the way south!", t)
        tail = t.split("bars the way south!")[-1]
        self.assertNotIn("You are in a cavern whose walls glitter", tail)

    def test_snake_flees_caged_bird(self):
        t = run_game(["N", "TAKE CAGE", "N", "CATCH BIRD", "S", "S",
                      "IN", "TAKE KEYS", "TAKE LAMP", "LIGHT LAMP", "OUT",
                      "S", "D", "D", "UNLOCK GRATE", "OPEN GRATE", "D",
                      "S", "S", "QUIT"])
        self.assertIn("The snake is terrified of the caged songbird", t)
        tail = t.split("vanishes down the passage!")[-1]
        self.assertIn("You are in a cavern whose walls glitter", tail)

    # ------------------------------------------------------------ magic
    def test_plugh_road_house(self):
        t = run_game(["PLUGH", "QUIT"])
        self.assertIn("You are inside a small brick well house", t)

    def test_plugh_house_road(self):
        t = run_game(["PLUGH", "PLUGH", "QUIT"])
        tail = t.split("well house", 1)[-1]
        self.assertIn("You are standing at the end of a road", tail)

    def test_xyzzy_road_slit(self):
        t = run_game(["XYZZY", "QUIT"])
        self.assertIn("You are at the bottom of a 20-foot depression", t)

    def test_xyzzy_slit_road(self):
        t = run_game(["XYZZY", "XYZZY", "QUIT"])
        tail = t.split("20-foot depression", 1)[-1]
        self.assertIn("You are standing at the end of a road", tail)

    def test_plugh_nothing_in_cave(self):
        t = run_game(["S", "D", "PLUGH"])
        self.assertIn("Nothing happens.", t)

    def test_xyzzy_nothing_in_house(self):
        t = run_game(["IN", "XYZZY"])
        self.assertIn("Nothing happens.", t)

    # ------------------------------------------------------------ vittles
    def test_drink_from_stream(self):
        t = run_game(["DRINK", "QUIT"])
        self.assertIn("drink from the clear, cold stream", t)

    def test_drink_bottle(self):
        t = run_game(["IN", "TAKE BOTTLE", "DRINK BOTTLE", "DRINK", "QUIT"])
        self.assertIn("You have taken a drink from your bottle.", t)
        self.assertIn("There is nothing here to drink.", t)

    def test_drink_nothing(self):
        t = run_game(["IN", "DRINK"])
        self.assertIn("There is nothing here to drink.", t)

    def test_eat_food(self):
        t = run_game(["IN", "TAKE FOOD", "EAT", "EAT", "QUIT"])
        self.assertIn("That was delicious!", t)
        self.assertIn("There is nothing here to eat.", t)

    def test_fill_bottle(self):
        t = run_game(["IN", "TAKE BOTTLE", "DRINK BOTTLE", "FILL", "OUT", "S",
                      "FILL", "FILL", "QUIT"])
        self.assertIn("You have taken a drink from your bottle.", t)
        self.assertIn("There is nothing here to fill it with.", t)
        self.assertIn("Your bottle is now full of water.", t)
        self.assertIn("The bottle is already full.", t)

    def test_fill_without_bottle(self):
        t = run_game(["FILL"])
        self.assertIn("You aren't carrying the bottle.", t)

    # ------------------------------------------------------------ score etc
    def test_score_zero(self):
        t = run_game(["SCORE"])
        self.assertIn("You have scored 0 points out of a possible 60.", t)

    def test_score_after_deposit(self):
        t = run_game(["S", "D", "TAKE COINS", "XYZZY", "IN", "DROP COINS",
                      "SCORE", "QUIT"])
        self.assertIn("Your treasure is now safe in the well house.", t)
        self.assertIn("You have scored 12 points out of a possible 60.", t)

    def test_quit(self):
        t = run_game(["QUIT"])
        self.assertIn("Goodbye. Thank you for playing Adventure!", t)
        self.assertIn("You have scored 0 points", t)

    def test_help(self):
        t = run_game(["HELP", "QUIT"])
        self.assertIn("I know of PLACES, THINGS, and ACTIONS", t)
        self.assertIn("PLUGH", t)

    def test_treasure_not_at_house(self):
        t = run_game(["S", "D", "TAKE COINS", "DROP COINS", "SCORE", "QUIT"])
        self.assertNotIn("safe in the well house", t)
        self.assertIn("You have scored 0 points", t)

    # ------------------------------------------------------------ the game
    def test_full_walkthrough_wins(self):
        t = run_game(WALKTHROUGH)
        self.assertIn("You have deposited all five treasures", t)
        self.assertIn("You have won the game! Congratulations!", t)
        self.assertIn("You have scored 60 points out of a possible 60.", t)

    def test_walkthrough_puzzle_chain(self):
        t = run_game(WALKTHROUGH)
        self.assertIn("The snake is terrified of the caged songbird", t)
        self.assertIn("You unlock the grate with the brass keys.", t)
        self.assertIn("Taken.", t)


if __name__ == "__main__":
    unittest.main(verbosity=2)