#ANDES Lab - University of California, Merced
#Author: UCM ANDES Lab
#$Author: abeltran2 $
#$LastChangedDate: 2014-08-31 16:06:26 -0700 (Sun, 31 Aug 2014) $
#! /usr/bin/python
import sys
from TOSSIM import *
from CommandMsg import *

class TestSim:
    moteids=[]
    # COMMAND TYPES
    CMD_PING = 0
    CMD_NEIGHBOR_DUMP = 1
    CMD_ROUTE_DUMP=3
    CMD_PING_TTL = 7
    CMD_TEST_CLIENT = 4
    CMD_TEST_SERVER = 5
    CMD_CLIENT_CLOSE = 8
    CMD_PAUSE_RECEIVER = 10
    CMD_RESUME_RECEIVER = 11
    CMD_EXPECT_TRANSFER = 12
    CMD_STREAM_CLIENT = 13
    CMD_STREAM_START = 14
    CMD_STREAM_KEEP_OPEN = 15
    CMD_STREAM_SEND_AGAIN = 16
    TCP_MAX_TRANSFER = 65033

    # CHANNELS - see includes/channels.h
    COMMAND_CHANNEL="command";
    GENERAL_CHANNEL="general";

    # Project 1
    NEIGHBOR_CHANNEL="neighbor";
    FLOODING_CHANNEL="flooding";

    # Project 2
    ROUTING_CHANNEL="routing";

    # Project 3
    TRANSPORT_CHANNEL="Project3TGen";

    # Project 4
    SOCKET_CHANNEL = "Project4Socket"
    APP_CHANNEL = "Project4App"

    # Personal Debuggin Channels for some of the additional models implemented.
    HASHMAP_CHANNEL="hashmap";

    # Initialize Vars
    numMote=0

    def __init__(self):
        self.t = Tossim([])
        self.r = self.t.radio()

        #Create a Command Packet
        self.msg = CommandMsg()
        self.pkt = self.t.newPacket()
        self.pkt.setType(self.msg.get_amType())

    # Load a topo file and use it.
    def loadTopo(self, topoFile):
        print 'Creating Topo!'
        # Read topology file.
        topoFile = 'topo/'+topoFile
        f = open(topoFile, "r")
        self.numMote = int(f.readline());
        print 'Number of Motes', self.numMote
        for line in f:
            s = line.split()
            if s:
                print " ", s[0], " ", s[1], " ", s[2];
                self.r.add(int(s[0]), int(s[1]), float(s[2]))
                if not int(s[0]) in self.moteids:
                    self.moteids=self.moteids+[int(s[0])]
                if not int(s[1]) in self.moteids:
                    self.moteids=self.moteids+[int(s[1])]

    # Load a noise file and apply it.
    def loadNoise(self, noiseFile):
        if self.numMote == 0:
            print "Create a topo first"
            return;

        # Get and Create a Noise Model
        noiseFile = 'noise/'+noiseFile;
        noise = open(noiseFile, "r")
        for line in noise:
            str1 = line.strip()
            if str1:
                val = int(str1)
            for i in self.moteids:
                self.t.getNode(i).addNoiseTraceReading(val)

        for i in self.moteids:
            print "Creating noise model for ",i;
            self.t.getNode(i).createNoiseModel()

    def bootNode(self, nodeID):
        if self.numMote == 0:
            print "Create a topo first"
            return;
        self.t.getNode(nodeID).bootAtTime(1333*nodeID);

    def bootAll(self):
        i=0;
        for i in self.moteids:
            self.bootNode(i);

    def moteOff(self, nodeID):
        self.t.getNode(nodeID).turnOff();

    def moteOn(self, nodeID):
        self.t.getNode(nodeID).turnOn();

    def run(self, ticks):
        for i in range(ticks):
            self.t.runNextEvent()

    # Rough run time. tickPerSecond does not work.
    def runTime(self, amount):
        self.run(amount*1000)

    # Generic Command
    def sendCMD(self, ID, dest, payloadStr):
        self.msg.set_dest(dest);
        self.msg.set_id(ID);
        self.msg.setString_payload(payloadStr)

        self.pkt.setData(self.msg.data)
        self.pkt.setDestination(dest)
        self.pkt.deliver(dest, self.t.time()+5)

    def ping(self, source, dest, msg):
        self.sendCMD(self.CMD_PING, source, "{0}{1}".format(chr(dest),msg));
    
    def pingTTL(self, source, dest, ttl, msg):
        self.sendCMD(self.CMD_PING_TTL, source, "{0}{1}{2}".format(chr(dest), chr(ttl), msg));


    def neighborDMP(self, destination):
        self.sendCMD(self.CMD_NEIGHBOR_DUMP, destination, "neighbor command");

    def routeDMP(self, destination):
        self.sendCMD(self.CMD_ROUTE_DUMP, destination, "routing command");

    def addChannel(self, channelName, out=sys.stdout):
        print 'Adding Channel', channelName;
        self.t.addChannel(channelName, out);

    def cmdTestServer(self, serverAddress, listenPort=20):
        if not (0 <= listenPort <= 255):
            raise ValueError("Invalid listen port")

        payload = chr(listenPort)
        self.sendCMD(self.CMD_TEST_SERVER, serverAddress, payload)

    def cmdTestClient(self, clientAddress, serverAddress=4, srcPort=10, destPort=20, transferBytes=1024):
        if not (0 <= serverAddress <= 65535):
            raise ValueError("Invalid server address")

        if not (0 <= srcPort <= 255 and 0 <= destPort <= 255):
            raise ValueError("Invalid port")

        if not (0 <= transferBytes <= self.TCP_MAX_TRANSFER):
            raise ValueError("Invalid transfer length")

        payload = "".join([chr((serverAddress >> 8) & 0xFF), chr(serverAddress & 0xFF), chr(srcPort), chr(destPort), chr((transferBytes >> 8) & 0xFF), chr(transferBytes & 0xFF)])
        self.sendCMD(self.CMD_TEST_CLIENT, clientAddress, payload)

    def cmdClientClose(self, clientAddress,serverAddress, srcPort, destPort):
        payload = "{0}{1}{2}{3}".format(chr((serverAddress >> 8) & 0xFF), chr(serverAddress & 0xFF), chr(srcPort), chr(destPort))

        self.sendCMD(self.CMD_CLIENT_CLOSE, clientAddress, payload)

    def cmdPauseReceiver(self, receiverAddress, clientAddress, clientPort, serverPort):
        payload = "".join([chr((clientAddress >> 8) & 0xFF), chr(clientAddress & 0xFF), chr(serverPort), chr(clientPort)])
        self.sendCMD(self.CMD_PAUSE_RECEIVER, receiverAddress, payload)


    def cmdResumeReceiver(self, receiverAddress, clientAddress, clientPort, serverPort):
        payload = "".join([chr((clientAddress >> 8) & 0xFF), chr(clientAddress & 0xFF), chr(serverPort), chr(clientPort)])
        self.sendCMD(self.CMD_RESUME_RECEIVER, receiverAddress, payload)

    def cmdExpectTransfer(self, receiverAddress, clientAddress, clientPort, serverPort, expectedBytes):
        if not (0 <= expectedBytes <= self.TCP_MAX_TRANSFER):
            raise ValueError("Invalid expected transfer length")
        payload = "".join([chr((clientAddress >> 8) & 0xFF), chr(clientAddress & 0xFF), chr(serverPort), chr(clientPort), chr((expectedBytes >> 8) & 0xFF), chr(expectedBytes & 0xFF)])
        self.sendCMD(self.CMD_EXPECT_TRANSFER, receiverAddress, payload)

    def cmdStreamServer(self, node, port):
        self.cmdTestServer(node, port)


    def cmdStreamClient(self, node, localPort, serverNode, serverPort, tag):
        if not (1 <= serverNode <= 65534):
            raise ValueError("Invalid server address")
        if not (1 <= localPort <= 254):
            raise ValueError("Invalid local port")
        if not (1 <= serverPort <= 254):
            raise ValueError("Invalid server port")
        if len(tag) != 1 or not (32 <= ord(tag) <= 126):
            raise ValueError("Tag must be one printable character")

        payload = "".join([chr((serverNode >> 8) & 0xFF), chr(serverNode & 0xFF), chr(localPort), chr(serverPort), tag])

        self.sendCMD(self.CMD_STREAM_CLIENT, node, payload)


    def cmdStreamStart(self, node, localPort):
        if not (1 <= localPort <= 254):
            raise ValueError("Invalid local port")
        self.sendCMD(self.CMD_STREAM_START, node,chr(localPort))

    def cmdStreamKeepOpen(self, node, localPort):
        if not (1 <= localPort <= 254):
            raise ValueError("Invalid local port")
        self.sendCMD(self.CMD_STREAM_KEEP_OPEN, node, chr(localPort))


    def cmdStreamSendAgain(self, node, localPort, tag):
        if not (1 <= localPort <= 254):
            raise ValueError("Invalid local port")
        if len(tag) != 1 or not (32 <= ord(tag) <= 126):
            raise ValueError("Invalid tag")
        payload = chr(localPort) + tag
        self.sendCMD(self.CMD_STREAM_SEND_AGAIN, node, payload)

def main():
    s = TestSim()

    # Load our four-node line topology
    s.loadTopo("dv_line4.topo")
    s.loadNoise("no_noise.txt")

    # Boot all four nodes
    s.bootAll()

    # Enable debugging output
    s.addChannel(s.COMMAND_CHANNEL)
    s.addChannel(s.GENERAL_CHANNEL)
    s.addChannel(s.NEIGHBOR_CHANNEL)
    s.addChannel(s.ROUTING_CHANNEL)

    # Give neighbor discovery and distance vector time to run
    s.runTime(100)

    # Print routing tables for Node 1 and Node 4
    s.routeDMP(1)
    s.runTime(5)

    s.routeDMP(4)
    s.runTime(5)

    # Test multi-hop communication
    s.ping(1, 4, "Hello Node 4!")
    s.runTime(30)

if __name__ == '__main__':
    main()
