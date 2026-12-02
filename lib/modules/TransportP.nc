#include "../../includes/packet.h"
#include "../../includes/protocol.h"
#include "../../includes/transportPacket.h"
#include "../../includes/channels.h"
#include <Timer.h>
#include <string.h>

module TransportP{
    provides interface MidTransport;

    uses interface IP;
    uses interface Timer<TMilli> as RetryTimer;
}

implementation{
    enum{
        ST_FREE = 0,
        ST_SYN_SENT,
        ST_SYN_RCVD,
        ST_ESTABLISHED,
        ST_FIN_WAIT_1,
        ST_FIN_WAIT_2,
        ST_CLOSE_WAIT,
        ST_LAST_ACK,
        ST_LINGER,
        ST_FAILED
    };

    typedef struct connection{
        uint8_t used;
        uint8_t state;
        uint8_t isClient;

        uint16_t remoteAddress;
        uint8_t localPort;
        uint8_t remotePort;

        uint16_t sndUna;
        uint16_t sndNext;
        uint16_t rcvNext;

        uint16_t dataOffset;
        uint16_t receivedTotal;

        uint8_t sendBuffer[TCP_BUFFER_SIZE];
        uint16_t sendBase;
        uint16_t sendEnd;
        uint8_t peerWindow;
        uint16_t sendNextOffset;
        uint16_t dataStartSeq;

        uint8_t recvBuffer[TCP_BUFFER_SIZE];
        uint8_t recvLength;

        uint8_t waiting;
        uint8_t pendingFlags;
        uint16_t pendingSeq;
        uint16_t pendingAck;
        uint8_t pendingLength;
        uint8_t pendingData[TCP_MAX_DATA];
        uint8_t closeRequested;
        uint8_t peerFinReceived;
        uint8_t pendingSent;

        uint8_t retries;
        uint8_t elapsed;
        uint8_t dataElapsed;
        uint8_t dataRetries;
        uint8_t lingerTicks;
        uint8_t probeRetries;
        uint16_t finWaitTicks;
        uint8_t localSendElapsed;
        uint8_t localSendRetries;
    }connection_t;

    connection_t connections[TCP_MAX_CONNECTIONS];

    uint8_t listening = 0;
    uint8_t listeningPort = 0;

    uint8_t timerStarted = 0;
    uint16_t networkPacketId = 0;

    error_t transmit(connection_t* c, uint8_t flags, uint16_t seq, uint16_t ack, uint8_t* data, uint8_t length, uint8_t remember);
    void sendAck(connection_t* c);
    void sendNextData(connection_t* c);
    void retransmitData(connection_t* c);
    void sendFin(connection_t* c);
    void handleSegment(pack* packet, tcp_segment_t* seg);

    void startTimer(){
        if(!timerStarted){
            timerStarted = TRUE;
            call RetryTimer.startPeriodic(TCP_TIMER_MS);
        }
    }

    void clearConnection(connection_t* c){
        memset(c, 0, sizeof(connection_t));
        c->state = ST_FREE;
    }

    void changeState(connection_t* c, uint8_t newState){
        if(c->state == ST_FREE){
            dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u CONNECTION_ALLOCATED state=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state);
        }

        dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u " "STATE_CHANGE old=%u new=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state, newState);
        c->state = newState;
    }

    void failConnection(connection_t* c){
        if(!c->used || c->state == ST_FAILED){
            return;
        }

        dbg(TRANSPORT_CHANNEL, "node=%u CONNECTION_FAILED peer=%u localPort=%u remotePort=%u accepted=%u acknowledged=%u\n", TOS_NODE_ID, c->remoteAddress, c->localPort, c->remotePort, c->sendEnd, c->sendBase);

        changeState(c, ST_FAILED);
        c->waiting = FALSE;
        c->closeRequested = TRUE;

        c->elapsed = 0;
        c->dataElapsed = 0;
        c->lingerTicks = 0;

        signal MidTransport.connectionFailed(c->remoteAddress, c->localPort, c->remotePort);
    }

    void releaseConnection(connection_t* c){

        uint16_t remoteAddress = c->remoteAddress;
        uint8_t localPort = c->localPort;
        uint8_t remotePort = c->remotePort;

        uint8_t failed = c->state == ST_FAILED;

        dbg(TRANSPORT_CHANNEL, "node=%u CONNECTION_RELEASED " "peer=%u localPort=%u remotePort=%u " "failed=%u accepted=%u acknowledged=%u " "received=%u unread=%u\n", TOS_NODE_ID, remoteAddress, localPort, remotePort, failed, c->sendEnd, c->sendBase, c->receivedTotal, c->recvLength);

        clearConnection(c);

        if(failed){
            signal MidTransport.failedReleased(remoteAddress, localPort, remotePort);
        }
        else{
            signal MidTransport.connectionClosed(remoteAddress, localPort, remotePort);
        }
    }

    connection_t* allocateConnection(){
        uint8_t i;

        for(i = 0; i < TCP_MAX_CONNECTIONS; i++){
            if(!connections[i].used){
                clearConnection(&connections[i]);
                connections[i].used = TRUE;
                return &connections[i];
            }
        }

        return NULL;
    }

    connection_t* findConnection(uint16_t remote, uint8_t localPort, uint8_t remotePort){
        uint8_t i;
        for(i = 0; i < TCP_MAX_CONNECTIONS; i++){
            connection_t* c = &connections[i];
            if(c->used && c->remoteAddress == remote && c->localPort == localPort && c->remotePort == remotePort){
                return c;
            }
        }
        return NULL;
    }

    error_t transmit(connection_t* c, uint8_t flags, uint16_t seq, uint16_t ack, uint8_t* data, uint8_t length,uint8_t remember){
        pack packet;
        tcp_segment_t seg;
        uint8_t i;
        error_t result;

        if(length > TCP_MAX_DATA){
            return FAIL;
        }

        memset(&packet, 0, sizeof(packet));
        memset(&seg, 0, sizeof(seg));

        packet.src = TOS_NODE_ID;
        packet.dest = c->remoteAddress;
        packet.TTL = MAX_TTL;
        packet.protocol = PROTOCOL_TCP;

        packet.seq = networkPacketId++;

        seg.srcPort = c->localPort;
        seg.destPort = c->remotePort;
        seg.flags = flags;
        seg.seq = seq;
        seg.ack = ack;
        seg.window = TCP_BUFFER_SIZE - c->recvLength;
        seg.length = length;

        for(i = 0; i < length; i++){
            seg.data[i] = data[i];
        }

        tcpEncode(&packet, &seg);

        result = call IP.send(packet);

        dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u " "TCP_TX state=%u flags=%u seq=%u ack=%u " "len=%u wnd=%u peerWnd=%u result=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state, flags, seq, ack, length, seg.window, c->peerWindow, result);

        if(result != SUCCESS){
            dbg(TRANSPORT_CHANNEL, "node=%u LOCAL_SEND_FAILED peer=%u flags=%u seq=%u error=%u\n", TOS_NODE_ID, c->remoteAddress, flags, seq, result);
        }

        if(remember){
            c->waiting = TRUE;
            c->pendingSent = (result == SUCCESS);
            c->pendingFlags = flags;
            c->pendingSeq = seq;
            c->pendingAck = ack;
            c->pendingLength = length;

            for(i = 0; i < length; i++){
                c->pendingData[i] = data[i];
            }

            c->retries = 0;
            c->elapsed = 0;
        }
        return result;
    }

    void resendPending(connection_t* c){
        if(!c->waiting){
            return;
        }

        dbg(TRANSPORT_CHANNEL, "t=%lu node=%u RETRANSMIT peer=%u flags=%u seq=%u retry=%u\n", (unsigned long) call RetryTimer.getNow(), TOS_NODE_ID,c->remoteAddress, c->pendingFlags, c->pendingSeq, c->retries);

        if(transmit(c, c->pendingFlags, c->pendingSeq, c->pendingAck, c->pendingData, c->pendingLength, FALSE) == SUCCESS){
            if(!c->pendingSent){
                c->pendingSent = TRUE;

                if(c->pendingFlags & (TCP_SYN | TCP_FIN)){
                    c->sndNext = c->pendingSeq + 1;
                }
            }
        }
    }

    void sendAck(connection_t* c){
        transmit(c, TCP_ACK, c->sndNext, c->rcvNext, NULL, 0, FALSE);
    }

    void retransmitData(connection_t* c){
        uint8_t buffer[TCP_MAX_DATA];
        uint8_t i;
        uint8_t length;
        uint16_t offset;
        uint16_t remaining;

        // Start retransmitting from the first unacknowledged byte
        offset = c->sendBase;

        while(offset < c->sendNextOffset){
            remaining = c->sendNextOffset - offset;

            length = remaining > TCP_MAX_DATA ?
                     TCP_MAX_DATA : (uint8_t)remaining;

            for(i = 0; i < length; i++){
                buffer[i] = c->sendBuffer[
                    (offset + i) % TCP_BUFFER_SIZE
                ];
            }

            if(transmit(c, TCP_DATA, (uint16_t)(c->dataStartSeq + offset), c->rcvNext, buffer, length, FALSE) != SUCCESS){
                break;
            }

            dbg(TRANSPORT_CHANNEL, "node=%u GBN_RETRANSMIT offset=%u len=%u\n", TOS_NODE_ID, offset, length);

            offset += length;
        }
    }

    void sendNextData(connection_t* c){
        uint8_t buffer[TCP_MAX_DATA];
        uint8_t length;
        uint8_t i;
        uint16_t remaining;
        uint16_t bytesInFlight;
        uint16_t allowedWindow;

        if(c->state != ST_ESTABLISHED && c->state != ST_CLOSE_WAIT){
            return;
        }

        if(c->waiting){
            return;
        }

        if(c->closeRequested && c->sendBase == c->sendEnd && c->sendNextOffset == c->sendEnd){
            sendFin(c);
            return;
        }

        allowedWindow = TCP_SEND_WINDOW;

        if(c->peerWindow < allowedWindow){
            allowedWindow = c->peerWindow;
        }

        while(c->sendNextOffset < c->sendEnd){
            bytesInFlight = c->sendNextOffset - c->sendBase;

            if(bytesInFlight >= allowedWindow){
                break;
            }

            remaining = c->sendEnd - c->sendNextOffset;

            if(remaining > allowedWindow - bytesInFlight){
                remaining = allowedWindow - bytesInFlight;
            }

            length = remaining > TCP_MAX_DATA ?
                     TCP_MAX_DATA : (uint8_t)remaining;

            if(length == 0){
                break;
            }

            for(i = 0; i < length; i++){
                buffer[i] = c->sendBuffer[
                    (c->sendNextOffset + i) % TCP_BUFFER_SIZE
                ];
            }

            if(transmit(c, TCP_DATA, (uint16_t)(c->dataStartSeq + c->sendNextOffset), c->rcvNext, buffer, length, FALSE) != SUCCESS){
                break;
            }

            c->sendNextOffset += length;
            c->sndNext += length;

            dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u DATA_SENT state=%u seq=%u len=%u outstanding=%u peerWnd=%u queued=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state, c->sndNext - length, length, c->sendNextOffset - c->sendBase, c->peerWindow, c->sendEnd - c->sendBase);
        }
    }

    void sendFin(connection_t* c){
        uint16_t seq;

        if(c->waiting){
            return;
        }

        if(c->sndNext >= TCP_MAX_SEQUENCE){
            failConnection(c);
            return;
        }

        seq = c->sndNext;

        if(c->state == ST_ESTABLISHED){
            changeState(c, ST_FIN_WAIT_1);
        }
        else if(c->state == ST_CLOSE_WAIT){
            changeState(c, ST_LAST_ACK);
        }
        else{
            return;
        }

        transmit(c, TCP_FIN, seq, c->rcvNext, NULL, 0, TRUE);

        if(c->pendingSent){
            c->sndNext++;
        }

        dbg(TRANSPORT_CHANNEL, "node=%u FIN_SENT peer=%u state=%u\n", TOS_NODE_ID, c->remoteAddress, c->state);
    }

    void enterLinger(connection_t* c){
        changeState(c, ST_LINGER);
        c->waiting = FALSE;
        c->lingerTicks = 0;
        dbg(TRANSPORT_CHANNEL, "node=%u CONNECTION_CLOSING peer=%u\n", TOS_NODE_ID, c->remoteAddress);
    }

    command void MidTransport.listen(uint8_t port){
        listening = TRUE;
        listeningPort = port;

        startTimer();

        dbg(TRANSPORT_CHANNEL, "node=%u LISTEN port=%u\n", TOS_NODE_ID, port);
    }

    command void MidTransport.stopListen(uint8_t port){
        if(listening && listeningPort == port){
            listening = FALSE;
            listeningPort = 0;
        }
    }

    command error_t MidTransport.connect(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
        connection_t* c;

        startTimer();

        if(findConnection(remoteAddress, localPort, remotePort) != NULL){
            dbg(TRANSPORT_CHANNEL, "node=%u CONNECT_REJECTED tuple already in use\n", TOS_NODE_ID);
            return EBUSY;
        }

        c = allocateConnection();

        if(c == NULL){
            dbg(TRANSPORT_CHANNEL, "node=%u CONNECT_FAILED no sockets\n", TOS_NODE_ID);
            return FAIL;
        }

        c->isClient = TRUE;
        c->remoteAddress = remoteAddress;
        c->localPort = localPort;
        c->remotePort = remotePort;
        changeState(c, ST_SYN_SENT);        c->sndUna = TCP_CLIENT_ISN;
        c->sndNext = TCP_CLIENT_ISN;
        c->dataStartSeq = TCP_CLIENT_ISN + 1;
        c->sendBase = 0;
        c->sendEnd = 0;
        c->peerWindow = TCP_BUFFER_SIZE;
        c->sendNextOffset = 0;

        dbg(TRANSPORT_CHANNEL, "node=%u SYN_SENT peer=%u\n", TOS_NODE_ID, remoteAddress);
        transmit(c, TCP_SYN, TCP_CLIENT_ISN, 0, NULL, 0, TRUE);
        if(c->pendingSent){
            c->sndNext = TCP_CLIENT_ISN + 1;
        }
        return SUCCESS;
    }

    command uint8_t MidTransport.write(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort, uint8_t* data, uint8_t length){
        connection_t* c;
        uint16_t available;
        uint16_t sequenceRemaining;
        uint8_t accepted;
        uint8_t i;

        c = findConnection(remoteAddress, localPort, remotePort);

        if(c == NULL || c->state != ST_ESTABLISHED || c->closeRequested || data == NULL || length == 0){
            return 0;
        }

        if(c->sendEnd >= TCP_MAX_TRANSFER){
            return 0;
        }

        sequenceRemaining = TCP_MAX_TRANSFER - c->sendEnd;

        available = TCP_BUFFER_SIZE - (c->sendEnd - c->sendBase);

        if(available > sequenceRemaining){
            available = sequenceRemaining;
        }

        accepted = length;

        if(accepted > available){
            accepted = (uint8_t)available;
        }

        for(i = 0; i < accepted; i++){
            c->sendBuffer[(c->sendEnd + i) % TCP_BUFFER_SIZE] = data[i];
        }

        c->sendEnd += accepted;

        if(accepted > 0){
            dbg(TRANSPORT_CHANNEL, "node=%u TRANSPORT_WRITE accepted=%u queuedTotal=%u\n", TOS_NODE_ID, accepted, c->sendEnd);
            sendNextData(c);
        }

        return accepted;
    }

    command uint8_t MidTransport.read( uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort, uint8_t* buffer, uint8_t maxLength){
        connection_t* c;
        uint8_t count;
        uint8_t i;

        c = findConnection(remoteAddress, localPort, remotePort);

        if(c == NULL || buffer == NULL || maxLength == 0){
            return 0;
        }
        if(c->state != ST_ESTABLISHED && c->state != ST_CLOSE_WAIT && c->state != ST_LAST_ACK && c->state != ST_FIN_WAIT_1 && c->state != ST_FIN_WAIT_2 && c->state != ST_LINGER && c->state != ST_FAILED){
            return 0;
        }
        if(c->recvLength == 0){
            return 0;
        }

        count = c->recvLength;

        if(count > maxLength){
            count = maxLength;
        }

        for(i = 0; i < count; i++){
            buffer[i] = c->recvBuffer[i];
        }

        for(i = count; i < c->recvLength; i++){
            c->recvBuffer[i - count] = c->recvBuffer[i];
        }

        c->recvLength -= count;

        dbg(TRANSPORT_CHANNEL, "node=%u TRANSPORT_READ consumed=%u remaining=%u\n", TOS_NODE_ID, count, c->recvLength);

        if(c->state == ST_ESTABLISHED || c->state == ST_CLOSE_WAIT || c->state == ST_LAST_ACK || c->state == ST_FIN_WAIT_1 || c->state == ST_FIN_WAIT_2){
            sendAck(c);
        }

        return count;
    }

    command void MidTransport.close(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
        connection_t* c;
        c = findConnection(remoteAddress, localPort, remotePort);

        if(c == NULL){
            dbg(TRANSPORT_CHANNEL, "node=%u CLOSE_FAILED no connection\n", TOS_NODE_ID);
            return;
        }

        if(c->state != ST_ESTABLISHED){
            return;
        }

        c->closeRequested = TRUE;

        dbg(TRANSPORT_CHANNEL, "node=%u CLOSE_REQUESTED peer=%u\n", TOS_NODE_ID,remoteAddress);

        sendNextData(c);
    } 

    command void MidTransport.abort(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
        connection_t* c;

        c = findConnection(
        remoteAddress,
        localPort,
        remotePort);

        if(c == NULL){
            return;
        }

        c->recvLength = 0;

        if(c->state != ST_FAILED){
            failConnection(c);
        }

        dbg(TRANSPORT_CHANNEL, "node=%u CONNECTION_ABORTED " "peer=%u localPort=%u remotePort=%u\n", TOS_NODE_ID, remoteAddress, localPort, remotePort);
    }

    void handleSegment(pack* packet, tcp_segment_t* seg){
        connection_t* c;
        uint8_t i;
        bool allowed = TRUE;

        if(seg->window > TCP_BUFFER_SIZE){
            return;
        }

        if(seg->flags != TCP_DATA && seg->length != 0){
            return;
        }

        if(seg->flags == TCP_DATA && seg->length == 0){
            return;
        }

        if(seg->flags != TCP_SYN && seg->flags != (TCP_SYN | TCP_ACK) && seg->flags != TCP_ACK && seg->flags != TCP_FIN && seg->flags != TCP_DATA && seg->flags != TCP_PROBE){
            return;
        }

        if(seg->flags == TCP_SYN && seg->seq != TCP_CLIENT_ISN){
            return;
        }

        if(seg->flags == (TCP_SYN | TCP_ACK) && seg->seq != TCP_SERVER_ISN){
            return;
        }

        c = findConnection(packet->src, seg->destPort, seg->srcPort);

        if(c == NULL){
            if(seg->flags != TCP_SYN || !listening || seg->destPort != listeningPort || seg->length != 0){
                return;
            }

            c = allocateConnection();

            if(c == NULL){
                return;
            }
            signal MidTransport.incomingConnection(
                packet->src, seg->destPort, seg->srcPort, &allowed);

            if(!allowed){
                clearConnection(c);
                return;
            }

            c->remoteAddress = packet->src;
            c->localPort = seg->destPort;
            c->remotePort = seg->srcPort;
            changeState(c, ST_SYN_RCVD);
            c->rcvNext = seg->seq + 1;
            c->sndUna = TCP_SERVER_ISN;
            c->sndNext = TCP_SERVER_ISN;
            c->dataStartSeq = TCP_SERVER_ISN + 1;
            c->peerWindow = seg->window;
            c->sendBase = 0;
            c->sendEnd = 0;
            c->sendNextOffset = 0;

            dbg(TRANSPORT_CHANNEL, "node=%u SYN_RECEIVED peer=%u\n", TOS_NODE_ID, packet->src);

            transmit(c, TCP_SYN | TCP_ACK, TCP_SERVER_ISN, c->rcvNext, NULL, 0, TRUE);
            if(c->pendingSent){
                c->sndNext = TCP_SERVER_ISN + 1;
            }
            return;
        }

        if(c->state == ST_FAILED){
            return;
        }

        if(seg->flags == (TCP_SYN | TCP_ACK)){
            if(c->state == ST_SYN_SENT && c->pendingSent && seg->ack == c->sndNext && seg->length == 0){
                c->rcvNext = seg->seq + 1;
                c->sndUna = seg->ack;
                c->peerWindow = seg->window;
                c->waiting = FALSE;
                changeState(c, ST_ESTABLISHED);

                dbg(TRANSPORT_CHANNEL, "node=%u ESTABLISHED client peer=%u\n", TOS_NODE_ID, packet->src);

                sendAck(c);
                signal MidTransport.connected(c->remoteAddress, c->localPort, c->remotePort);
            }
            else if(c->isClient && c->state == ST_ESTABLISHED && seg->seq + 1 == c->rcvNext && seg->ack == c->dataStartSeq){
                sendAck(c);
                dbg(TRANSPORT_CHANNEL, "node=%u DUPLICATE_SYN_ACK peer=%u\n", TOS_NODE_ID, packet->src);
            }
            return;
        }

        if(seg->flags == TCP_SYN){
            if (c->state == ST_SYN_RCVD && seg->seq + 1 == c->rcvNext){
                resendPending(c);
            }

            return;
        }

        if(c->state == ST_SYN_RCVD){
            if(seg->flags == TCP_ACK && c->pendingSent && seg->ack == c->sndNext && seg->length == 0){
                c->sndUna = seg->ack;
                c->peerWindow = seg->window;
                c->waiting = FALSE;
                changeState(c, ST_ESTABLISHED);
                dbg(TRANSPORT_CHANNEL, "node=%u ESTABLISHED server peer=%u\n", TOS_NODE_ID, packet->src);
                //notify socket layer that an incomin connection is established
                signal MidTransport.connected(c->remoteAddress, c->localPort, c->remotePort);
            }
            return;
        }

        if(seg->flags == TCP_PROBE){
             if(c->state == ST_ESTABLISHED || c->state == ST_FIN_WAIT_1 || c->state == ST_FIN_WAIT_2 || c->state == ST_CLOSE_WAIT){
                dbg(TRANSPORT_CHANNEL,"node=%u WINDOW_PROBE_RECEIVED wnd=%u\n", TOS_NODE_ID,TCP_BUFFER_SIZE - c->recvLength);
                sendAck(c);
            }
            return;
        }

        if(seg->flags == TCP_DATA){
            if(c->peerFinReceived || c->state == ST_CLOSE_WAIT || c->state == ST_LAST_ACK || c->state == ST_LINGER){
                sendAck(c);
                return;
            }

            if(c->state != ST_ESTABLISHED && c->state != ST_FIN_WAIT_1 && c->state != ST_FIN_WAIT_2){
                return;
            }

            if(seg->length == 0){
                return;
            }

            if(seg->seq == c->rcvNext && seg->length <= TCP_BUFFER_SIZE - c->recvLength && (uint32_t)c->rcvNext + seg->length < TCP_MAX_SEQUENCE && (uint32_t)c->receivedTotal + seg->length <= TCP_MAX_TRANSFER){
                for (i = 0; i < seg->length; i++){
                    c->recvBuffer[c->recvLength + i] = seg->data[i];
                }
                c->recvLength += seg->length;
                c->rcvNext += seg->length;
                c->receivedTotal += seg->length;

                dbg(TRANSPORT_CHANNEL, "node=%u DATA_RECEIVED peer=%u seq=%u len=%u nextExpected=%u\n", TOS_NODE_ID, packet->src, seg->seq, seg->length, c->rcvNext);
                signal MidTransport.dataReady(c->remoteAddress, c->localPort, c->remotePort);
            }
            else{
                dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u DATA_DISCARDED state=%u reason=%s seq=%u expected=%u len=%u freeSpace=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state, seg->seq < c->rcvNext ? "DUPLICATE" : seg->seq > c->rcvNext ? "OUT_OF_ORDER" : seg->length > TCP_BUFFER_SIZE - c->recvLength ?     "BUFFER_FULL" : "SEQUENCE_LIMIT", seg->seq, c->rcvNext, seg->length, TCP_BUFFER_SIZE - c->recvLength);
            }
            sendAck(c);
            return;
        }

        if(seg->flags == TCP_ACK){
            uint16_t ackedOffset;

            if(c->state == ST_ESTABLISHED || c->state == ST_CLOSE_WAIT){
                // Reject ACKs outside the transmitted range
                if(seg->ack < c->sndUna || seg->ack > c->sndNext){
                    return;
                }

                ackedOffset = (uint16_t)(seg->ack - c->dataStartSeq);

                if(ackedOffset > c->sendNextOffset){
                    return;
                }

                if(c->peerWindow != seg->window){
                    dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u WINDOW_UPDATE state=%u oldWnd=%u newWnd=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state, c->peerWindow, seg->window);
                }
                
                c->peerWindow = seg->window;
                c->probeRetries = 0;

                if(ackedOffset > c->sendBase){

                c->sendBase = ackedOffset;
                c->dataOffset = ackedOffset;
                c->sndUna = seg->ack;

                c->dataElapsed = 0;
                c->dataRetries = 0;

                dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u DATA_ACKNOWLEDGED state=%u accepted=%u acknowledged=%u ack=%u outstanding=%u peerWnd=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state, c->sendEnd, c->sendBase, seg->ack, c->sendNextOffset - c->sendBase, c->peerWindow);
                signal MidTransport.writeReady(c->remoteAddress, c->localPort, c->remotePort);
                }

                sendNextData(c);
                return;
            }

            if(!c->waiting || !c->pendingSent){
                return;
            }

            if(seg->ack != c->sndNext || seg->ack <= c->sndUna){
                return;
            }

            if(c->pendingFlags == TCP_FIN){
                c->sndUna = seg->ack;
                c->waiting = FALSE;

                if(c->state == ST_FIN_WAIT_1){

                    if(c->peerFinReceived){
                        enterLinger(c);
                    }
                    else{
                        changeState(c, ST_FIN_WAIT_2);
                        c->finWaitTicks = 0;
                        dbg(TRANSPORT_CHANNEL, "node=%u FIN_WAIT_2 peer=%u\n", TOS_NODE_ID, packet->src);
                    }
                }           
                else if(c->state == ST_LAST_ACK){
                    enterLinger(c);
                }
            }
            return;
        }

        if(seg->flags == TCP_FIN){
            if(c->state != ST_ESTABLISHED && c->state != ST_FIN_WAIT_1 && c->state != ST_FIN_WAIT_2 && c->state != ST_CLOSE_WAIT && c->state != ST_LAST_ACK && c->state != ST_LINGER){
                return;
            }

            if(seg->seq < c->rcvNext){
                sendAck(c);
                dbg(TRANSPORT_CHANNEL, "node=%u DUPLICATE_FIN peer=%u\n", TOS_NODE_ID, packet->src);

                if(c->state == ST_LINGER){
                    c->lingerTicks = 0;
                }
                return;
            }

            if(seg->seq > c->rcvNext){
                sendAck(c);
                dbg(TRANSPORT_CHANNEL, "node=%u OUT_OF_ORDER_FIN seq=%u expected=%u\n", TOS_NODE_ID, seg->seq, c->rcvNext);
                return;
            }

            if(c->peerFinReceived || c->state == ST_CLOSE_WAIT || c->state == ST_LAST_ACK || c->state == ST_LINGER){
                sendAck(c);
                return;
            }

            if(c->rcvNext >= TCP_MAX_SEQUENCE){
                sendAck(c);
                return;
            }

            c->rcvNext++;
            c->peerFinReceived = TRUE;

            signal MidTransport.peerClosed(
                c->remoteAddress,
                c->localPort,
                c->remotePort);

            sendAck(c);

            dbg(TRANSPORT_CHANNEL, "node=%u FIN_RECEIVED peer=%u state=%u\n", TOS_NODE_ID, packet->src, c->state);

            if(c->state == ST_ESTABLISHED){
                changeState(c, ST_CLOSE_WAIT);
                c->closeRequested = TRUE;
                sendNextData(c);
            }
            else if(c->state == ST_FIN_WAIT_1){
                dbg(TRANSPORT_CHANNEL, "node=%u SIMULTANEOUS_CLOSE peer=%u\n", TOS_NODE_ID, packet->src);
            }
            else if(c->state == ST_FIN_WAIT_2){
                enterLinger(c);
            }
            return;
        }
    }

    event void IP.delivered(pack packet){
        tcp_segment_t seg;
        connection_t* c;

        if(packet.protocol != PROTOCOL_TCP){
            return;
        }

        if(!tcpDecode(&packet, &seg)){
            dbg(TRANSPORT_CHANNEL, "t=%lu node=%u MALFORMED_TCP_PACKET peer=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, packet.src);
            return;
        }
        c = findConnection(packet.src, seg.destPort, seg.srcPort);

        dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u TCP_RX state=%u flags=%u seq=%u ack=%u len=%u wnd=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, seg.destPort, packet.src, seg.srcPort, c == NULL ? ST_FREE : c->state, seg.flags, seg.seq, seg.ack, seg.length, seg.window);

        handleSegment(&packet, &seg);
    }      

    event void RetryTimer.fired(){
        uint8_t i;

        for(i = 0; i < TCP_MAX_CONNECTIONS; i++){
            connection_t* c = &connections[i];

            if(!c->used){
                continue;
            }

            if(c->state == ST_FAILED){
                if(c->lingerTicks < TCP_LINGER_TICKS){
                    c->lingerTicks++;
                }

                if(c->lingerTicks >= TCP_LINGER_TICKS && c->recvLength == 0){
                    releaseConnection(c);
                }
                continue;
            }

            if(c->state == ST_LINGER){
                if(c->lingerTicks < TCP_LINGER_TICKS){
                    c->lingerTicks++;
                }

                if(c->lingerTicks >= TCP_LINGER_TICKS && c->recvLength == 0){
                    releaseConnection(c);
                }
                continue;
            }

            if(c->state == ST_FIN_WAIT_2){
                c->finWaitTicks++;
                if(c->finWaitTicks >= TCP_FIN_WAIT_TICKS){
                    dbg(TRANSPORT_CHANNEL, "node=%u FIN_WAIT_TIMEOUT peer=%u\n", TOS_NODE_ID, c->remoteAddress);
                    failConnection(c);
                    continue;
                }
            }

            // Recover from a lost window reopening update
            if((c->state == ST_ESTABLISHED || c->state == ST_CLOSE_WAIT) && c->peerWindow == 0 && c->sendBase < c->sendEnd && c->sendNextOffset == c->sendBase){
                c->dataElapsed++;

                if(c->dataElapsed >= TCP_RTO_TICKS){
                    c->dataElapsed = 0;

                    if(c->probeRetries >= TCP_MAX_PROBE_RETRIES){
                        dbg(TRANSPORT_CHANNEL, "node=%u WINDOW_PROBE_TIMEOUT peer=%u\n", TOS_NODE_ID, c->remoteAddress);
                        failConnection(c);
                        continue;
                    }

                    c->probeRetries++;

                    dbg(TRANSPORT_CHANNEL, "node=%u WINDOW_PROBE_SENT peer=%u retry=%u\n", TOS_NODE_ID, c->remoteAddress, c->probeRetries);
                    transmit(c, TCP_PROBE, c->sndNext, c->rcvNext, NULL, 0, FALSE);
                }
            }

            // DATA retransmission using Go-Back-N

            if((c->state == ST_ESTABLISHED || c->state == ST_CLOSE_WAIT) && c->peerWindow > 0 && c->sendBase < c->sendEnd && c->sendNextOffset == c->sendBase){
                uint16_t previousOffset;

                c->localSendElapsed++;

                if(c->localSendElapsed >= TCP_RTO_TICKS){
                    c->localSendElapsed = 0;

                    if(c->localSendRetries >= TCP_MAX_RETRIES){
                        dbg(TRANSPORT_CHANNEL, "node=%u LOCAL_SEND_RETRY_LIMIT peer=%u\n", TOS_NODE_ID, c->remoteAddress);
                        failConnection(c);
                        continue;
                    }

                    previousOffset = c->sendNextOffset;

                    sendNextData(c);

                    if(c->sendNextOffset == previousOffset){
                        c->localSendRetries++;
                    }
                    else{
                        c->localSendRetries = 0;
                    }
                }
            }
            else{
                c->localSendElapsed = 0;
                c->localSendRetries = 0;
            }

            if((c->state == ST_ESTABLISHED || c->state == ST_CLOSE_WAIT) && c->sendNextOffset > c->sendBase){
                c->dataElapsed++;

                if(c->dataElapsed >= TCP_RTO_TICKS){
                    c->dataElapsed = 0;

                    if(c->dataRetries >= TCP_MAX_RETRIES){
                        dbg(TRANSPORT_CHANNEL,
                            "node=%u CONNECTION_FAILED peer=%u DATA retry limit reached\n",
                            TOS_NODE_ID, c->remoteAddress);

                        failConnection(c);
                        continue;
                    }

                    c->dataRetries++;
                    dbg(TRANSPORT_CHANNEL, "t=%lu node=%u conn=%u:%u->%u:%u DATA_TIMEOUT state=%u retry=%u oldestUnacked=%u outstanding=%u\n", (unsigned long)call RetryTimer.getNow(), TOS_NODE_ID, TOS_NODE_ID, c->localPort, c->remoteAddress, c->remotePort, c->state, c->dataRetries, c->sndUna, c->sendNextOffset - c->sendBase);
                    retransmitData(c);
                }
            }

            // Existing SYN, SYN-ACK, and FIN retransmission
            if(!c->waiting){
                continue;
            }

            c->elapsed++;

            if(c->elapsed < TCP_RTO_TICKS){
                continue;
            }

            c->elapsed = 0;

            if(c->retries >= TCP_MAX_RETRIES){
                dbg(TRANSPORT_CHANNEL, "node=%u CONNECTION_FAILED peer=%u retry limit reached\n", TOS_NODE_ID, c->remoteAddress);
                failConnection(c);
                continue;
            }

            c->retries++;
            resendPending(c);
        }
    }
}