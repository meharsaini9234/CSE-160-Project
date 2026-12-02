import sys
import os
sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from TestSim import TestSim

s = TestSim()
s.loadTopo("project4_branch.topo")
s.loadNoise("no_noise.txt")
s.bootAll()

s.addChannel("command")
s.addChannel("routing")
s.addChannel("general")

s.runTime(100)

s.ping(1, 3, "Route13")
s.runTime(20)

s.ping(1, 4, "Route14")
s.runTime(20)

s.ping(4, 3, "Route43")
s.runTime(20)
