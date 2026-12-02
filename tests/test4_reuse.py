import sys
import os

sys.path.insert(0, os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..")
))

from TestSim import TestSim

s = TestSim()

s.loadTopo("project4_branch.topo")
s.loadNoise("no_noise.txt")
s.bootAll()

s.addChannel("command")
s.addChannel("routing")
s.addChannel("Project3TGen")
s.addChannel("Project4Socket")
s.addChannel("Project4App")

# Routing convergence
s.runTime(100)

# Start listener
s.cmdStreamServer(3, 41)
s.runTime(10)

# Prepare both connections
s.cmdStreamClient(1, 10, 3, 41, "A")
s.runTime(5)
s.cmdStreamClient(4, 10, 3, 41, "B")
s.runTime(100)

# Start both transfers
s.cmdStreamKeepOpen(1, 10)
s.runTime(5)
s.cmdStreamStart(1, 10)
s.runTime(5)
s.cmdStreamStart(4, 10)
s.runTime(500)
s.cmdStreamSendAgain(1, 10, "C")
s.runTime(500)

# Allow cleanup
s.runTime(200)
s.cmdStreamClient(4, 10, 3, 41, "D")
s.runTime(50)

s.cmdStreamStart(4, 10)
s.runTime(500)
s.runTime(200)
