#include "../../includes/socket.h"
#include "../../includes/channels.h"
#include <string.h>

module SocketP {
    provides interface Transport;
    uses interface MidTransport;
}

implementation {

    socket_descriptor_t sockets[MAX_NUM_OF_SOCKETS + 1];

    void clearSocket(socket_t fd){
        dbg(SOCKET_CHANNEL, "node=%u fd=%u SOCKET_RELEASED\n", TOS_NODE_ID, fd);
        memset(&sockets[fd], 0, sizeof(socket_descriptor_t));
    }

    bool validFd(socket_t fd) {
        return fd > 0 &&
               fd <= MAX_NUM_OF_SOCKETS &&
               sockets[fd].state != SOCK_FREE;
    }

    bool portInUse(uint8_t port){
        uint8_t i;

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++){
            if(sockets[i].state != SOCK_FREE && sockets[i].state != SOCK_ALLOCATED && sockets[i].localPort == port){
                return TRUE;
            }
        }

        return FALSE;
    }

    socket_t findSocket(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
        uint8_t i;

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++){
            if(sockets[i].state != SOCK_FREE && !sockets[i].transportReleased && sockets[i].localPort == localPort && sockets[i].remoteAddress == remoteAddress && sockets[i].remotePort == remotePort){
                return i;
            }
        }

        return SOCKET_INVALID_FD;
    }

    command int16_t Transport.socket() {
        uint8_t i;

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++) {
            if(sockets[i].state == SOCK_FREE) {
                memset(&sockets[i], 0, sizeof(socket_descriptor_t));
                sockets[i].state = SOCK_ALLOCATED;
                dbg(SOCKET_CHANNEL, "node=%u fd=%u SOCKET_ALLOCATED\n", TOS_NODE_ID, i);
                return i;
            }
        }

        return SOCKET_ERR_NO_RESOURCES;
    }

    command int16_t Transport.bind(socket_t fd, socket_addr_t* addr) {

        if(!validFd(fd)) {
        return SOCKET_ERR_BAD_FD;
        }

        if(sockets[fd].state != SOCK_ALLOCATED) {
        return SOCKET_ERR_BAD_STATE;
        }

        if(addr == NULL ||
            addr->addr != TOS_NODE_ID ||
            addr->port == 0 ||
            addr->port == ROOT_SOCKET_PORT) {
            return SOCKET_ERR_ADDRESS;
        }

        if(portInUse(addr->port)) {
        return SOCKET_ERR_ADDRESS_IN_USE;
        }

        sockets[fd].localPort = addr->port;
        sockets[fd].state = SOCK_BOUND;

        dbg(SOCKET_CHANNEL, "node=%u fd=%u BIND local=%u:%u\n", TOS_NODE_ID, fd, TOS_NODE_ID, sockets[fd].localPort);

        return SUCCESS;
    }

    command int16_t Transport.listen(socket_t fd, uint8_t backlog) {
        uint8_t i;

        if(!validFd(fd)) {
            return SOCKET_ERR_BAD_FD;
        }

        if(sockets[fd].state != SOCK_BOUND) {
            return SOCKET_ERR_BAD_STATE;
        }

        if(backlog == 0 || backlog > 2) {
            return SOCKET_ERR_NO_RESOURCES;
        }

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++) {
            if(sockets[i].state == SOCK_LISTENING) {
                return SOCKET_ERR_NO_RESOURCES;
            }
        }

        sockets[fd].backlog = backlog;
        sockets[fd].state = SOCK_LISTENING;

        call MidTransport.listen(sockets[fd].localPort);
        dbg(SOCKET_CHANNEL, "node=%u fd=%u LISTEN local=%u:%u backlog=%u\n", TOS_NODE_ID, fd, TOS_NODE_ID, sockets[fd].localPort, sockets[fd].backlog);

        return SUCCESS;
    }

    command int16_t Transport.connect(socket_t fd,
                                  socket_addr_t* addr) {
        error_t result;

        if(!validFd(fd)) {
            return SOCKET_ERR_BAD_FD;
        }

        if(sockets[fd].state != SOCK_BOUND) {
            return SOCKET_ERR_BAD_STATE;
        }

        if(addr == NULL ||
            addr->addr == 0 ||
            addr->addr == 65535 ||
            addr->port == 0 ||
            addr->port == ROOT_SOCKET_PORT) {
                return SOCKET_ERR_ADDRESS;
        }

        sockets[fd].remoteAddress = addr->addr;
        sockets[fd].remotePort = addr->port;
        sockets[fd].state = SOCK_CONNECTING;

        result = call MidTransport.connect(
            sockets[fd].remoteAddress,
            sockets[fd].localPort,
            sockets[fd].remotePort
        );

        if(result != SUCCESS) {
            sockets[fd].state = SOCK_BOUND;
            sockets[fd].remoteAddress = 0;
            sockets[fd].remotePort = 0;

            if(result == EBUSY) {
                return SOCKET_ERR_ADDRESS_IN_USE;
            }

            return SOCKET_ERR_NO_RESOURCES;
        }

        return SUCCESS;
    }

    command int16_t Transport.accept(socket_t fd) {
        uint8_t i;

        if(!validFd(fd)) {
            return SOCKET_ERR_BAD_FD;
        }

        if(sockets[fd].state != SOCK_LISTENING) {
            return SOCKET_ERR_BAD_STATE;
        }

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++) {
            if(sockets[i].state == SOCK_READY && sockets[i].listenerFd == fd) {
                if(sockets[i].transportReleased){
                    sockets[i].state = SOCK_CLOSED;
                }
                else{
                    sockets[i].state = SOCK_CONNECTED;
                }
                sockets[i].listenerFd = SOCKET_INVALID_FD;

                dbg(SOCKET_CHANNEL, "node=%u fd=%u ACCEPT local=%u:%u remote=%u:%u\n", TOS_NODE_ID, i, TOS_NODE_ID, sockets[i].localPort, sockets[i].remoteAddress, sockets[i].remotePort);

                return i;
            }
        }

        return SOCKET_ERR_WOULD_BLOCK;
    }

    command int16_t Transport.status(socket_t fd){

        if(!validFd(fd)){
            return SOCKET_ERR_BAD_FD;
        }

        return sockets[fd].state;
    }

    command int16_t Transport.getPeer(socket_t fd, socket_addr_t* addr){
        if(!validFd(fd)){
            return SOCKET_ERR_BAD_FD;
        }

        if(addr == NULL){
            return SOCKET_ERR_ADDRESS;
        }

        if(sockets[fd].state != SOCK_CONNECTED && sockets[fd].state != SOCK_CLOSING && sockets[fd].state != SOCK_CLOSED){
            return SOCKET_ERR_BAD_STATE;
        }

        addr->addr = sockets[fd].remoteAddress;
        addr->port = sockets[fd].remotePort;

        return SUCCESS;
    }

    command int16_t Transport.write(
        socket_t fd,
        uint8_t* buff,
        uint16_t bufflen){

        uint8_t length;
        uint8_t accepted;

        if(!validFd(fd)){
        return SOCKET_ERR_BAD_FD;
        }

        if(sockets[fd].state == SOCK_FAILED){
        return SOCKET_ERR_CONNECTION;
        }

        if(sockets[fd].state != SOCK_CONNECTED){
            return SOCKET_ERR_BAD_STATE;
        }

        if(bufflen == 0){
            return 0;
        }

        if(buff == NULL){
            return SOCKET_ERR_ADDRESS;
        }

        length = bufflen > SOCKET_BUFFER_SIZE
                ? SOCKET_BUFFER_SIZE
                : (uint8_t)bufflen;

        if(sockets[fd].peerClosed){
            return SOCKET_ERR_BAD_STATE;
        }

        accepted = call MidTransport.write(
            sockets[fd].remoteAddress,
            sockets[fd].localPort,
            sockets[fd].remotePort,
            buff,
            length);

        if(accepted == 0){
            return SOCKET_ERR_WOULD_BLOCK;
        }

        return accepted;
    }

    command int16_t Transport.read(socket_t fd, uint8_t* buff, uint16_t bufflen){

        uint8_t length;
        uint8_t count;

        if(!validFd(fd)){
            return SOCKET_ERR_BAD_FD;
        }

        if(sockets[fd].state != SOCK_CONNECTED && sockets[fd].state != SOCK_CLOSING && sockets[fd].state != SOCK_FAILED && sockets[fd].state != SOCK_CLOSED){
            return SOCKET_ERR_BAD_STATE;
        }

        if(bufflen == 0){
            return 0;
        }

        if(buff == NULL){
            return SOCKET_ERR_ADDRESS;
        }

        if(sockets[fd].transportReleased){
            if(sockets[fd].state == SOCK_FAILED){
                return SOCKET_ERR_CONNECTION;
            }

            return 0;
        }

        length = bufflen > SOCKET_BUFFER_SIZE ? SOCKET_BUFFER_SIZE : (uint8_t)bufflen;

        count = call MidTransport.read(sockets[fd].remoteAddress, sockets[fd].localPort, sockets[fd].remotePort, buff, length);

        if(count > 0){
            return count;
        }

        if(sockets[fd].state == SOCK_FAILED){
            return SOCKET_ERR_CONNECTION;
        }

        if(sockets[fd].peerClosed){
            dbg(SOCKET_CHANNEL, "node=%u fd=%u EOF local=%u:%u remote=%u:%u\n", TOS_NODE_ID, fd, TOS_NODE_ID, sockets[fd].localPort, sockets[fd].remoteAddress, sockets[fd].remotePort);
            return 0;
        }

        return SOCKET_ERR_WOULD_BLOCK;
    }

    command int16_t Transport.close(socket_t fd){
        uint8_t i;

        if(!validFd(fd)){
            return SOCKET_ERR_BAD_FD;
        }
        if(sockets[fd].state == SOCK_ALLOCATED || sockets[fd].state == SOCK_BOUND){
            clearSocket(fd);
            return SUCCESS;
        }

        if(sockets[fd].state == SOCK_CLOSED){
            clearSocket(fd);
            return SUCCESS;
        }

        if(sockets[fd].state == SOCK_FAILED){
            if(sockets[fd].transportReleased){
                clearSocket(fd);
            }
            else{

                sockets[fd].autoRelease = TRUE;

                call MidTransport.abort( sockets[fd].remoteAddress, sockets[fd].localPort, sockets[fd].remotePort);
            }

            return SUCCESS;
        }

        if(sockets[fd].state == SOCK_CONNECTING){

            sockets[fd].autoRelease = TRUE;

            call MidTransport.abort(sockets[fd].remoteAddress, sockets[fd].localPort, sockets[fd].remotePort);

            return SUCCESS;
        }

        if(sockets[fd].state == SOCK_LISTENING){

            call MidTransport.stopListen(sockets[fd].localPort);

            for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++){
                if(sockets[i].listenerFd == fd &&(sockets[i].state == SOCK_HANDSHAKING || sockets[i].state == SOCK_READY)){
                    sockets[i].autoRelease = TRUE;
                    sockets[i].listenerFd = SOCKET_INVALID_FD;

                    if(sockets[i].transportReleased){
                        clearSocket(i);
                    }
                    else{
                        call MidTransport.abort(sockets[i].remoteAddress, sockets[i].localPort, sockets[i].remotePort);
                    }
                }
            }

            clearSocket(fd);
            return SUCCESS;
        }

        if(sockets[fd].state == SOCK_CONNECTED){
            sockets[fd].state = SOCK_CLOSING;

            call MidTransport.close(sockets[fd].remoteAddress, sockets[fd].localPort, sockets[fd].remotePort);

            dbg(SOCKET_CHANNEL, "node=%u fd=%u SOCKET_CLOSING\n", TOS_NODE_ID, fd);

            return SUCCESS;
        }

        if(sockets[fd].state == SOCK_CLOSING){
            return SUCCESS;
        }

        return SOCKET_ERR_BAD_STATE;
    }

    event void MidTransport.incomingConnection(
        uint16_t remoteAddress,
        uint8_t localPort,
        uint8_t remotePort,
        bool* allowed) {

        socket_t listener = SOCKET_INVALID_FD;
        socket_t freeFd = SOCKET_INVALID_FD;
        uint8_t pending = 0;
        uint8_t i;

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++){
            if(sockets[i].state == SOCK_LISTENING &&
            sockets[i].localPort == localPort){
                listener = i;
                break;
            }
        }

        if(listener == SOCKET_INVALID_FD){
            *allowed = FALSE;
            return;
        }

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++){

            if(sockets[i].listenerFd == listener &&
            (sockets[i].state == SOCK_HANDSHAKING ||
                sockets[i].state == SOCK_READY)){
                pending++;
            }

            if(sockets[i].state == SOCK_FREE &&
            freeFd == SOCKET_INVALID_FD){
                freeFd = i;
            }
        }

        if(!(*allowed) ||
        pending >= sockets[listener].backlog ||
        freeFd == SOCKET_INVALID_FD){
            *allowed = FALSE;
            return;
        }

        memset(&sockets[freeFd], 0, sizeof(socket_descriptor_t));

        sockets[freeFd].state = SOCK_HANDSHAKING;
        sockets[freeFd].localPort = localPort;
        sockets[freeFd].remoteAddress = remoteAddress;
        sockets[freeFd].remotePort = remotePort;
        sockets[freeFd].listenerFd = listener;
    }

    event void MidTransport.connected(
        uint16_t remoteAddress,
        uint8_t localPort,
        uint8_t remotePort){

        socket_t fd = findSocket(
            remoteAddress, localPort, remotePort);

        if(fd == SOCKET_INVALID_FD){
            return;
        }

        if(sockets[fd].state == SOCK_CONNECTING){
            sockets[fd].state = SOCK_CONNECTED;
        }
        else if(sockets[fd].state == SOCK_HANDSHAKING){
            sockets[fd].state = SOCK_READY;
        }

        dbg(SOCKET_CHANNEL, "node=%u fd=%u CONNECTED local=%u:%u remote=%u:%u state=%u\n", TOS_NODE_ID, fd, TOS_NODE_ID, localPort, remoteAddress, remotePort, sockets[fd].state);
    }

    event void MidTransport.connectionFailed(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
        socket_t fd = findSocket(remoteAddress, localPort, remotePort);

        if(fd == SOCKET_INVALID_FD){
            return;
        }

        if(sockets[fd].listenerFd != SOCKET_INVALID_FD){
            sockets[fd].autoRelease = TRUE;
            sockets[fd].listenerFd = SOCKET_INVALID_FD;
        }

        sockets[fd].state = SOCK_FAILED;

        dbg(SOCKET_CHANNEL, "node=%u fd=%u SOCKET_FAILED\n", TOS_NODE_ID, fd);

        if(sockets[fd].autoRelease){
            call MidTransport.abort(remoteAddress, localPort, remotePort);
            }
    }

    event void MidTransport.connectionClosed(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
        socket_t fd = findSocket(remoteAddress, localPort, remotePort);

        if(fd == SOCKET_INVALID_FD){
            return;
        }

        sockets[fd].transportReleased = TRUE;
        sockets[fd].peerClosed = TRUE;

        if(sockets[fd].autoRelease){
            clearSocket(fd);
            return;
        }

        if(sockets[fd].state != SOCK_READY){
            sockets[fd].state = SOCK_CLOSED;
        }

        dbg(SOCKET_CHANNEL, "node=%u fd=%u SOCKET_CLOSED\n", TOS_NODE_ID, fd);
    }

    event void MidTransport.failedReleased(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
        socket_t fd = findSocket(remoteAddress, localPort, remotePort);
        if(fd == SOCKET_INVALID_FD){
            return;
        }

        sockets[fd].transportReleased = TRUE;
        sockets[fd].state = SOCK_FAILED;

        if(sockets[fd].autoRelease){
            clearSocket(fd);
        }
    }

    event void MidTransport.writeReady(
        uint16_t remoteAddress,
        uint8_t localPort,
        uint8_t remotePort){
    }

    event void MidTransport.dataReady(
        uint16_t remoteAddress,
        uint8_t localPort,
        uint8_t remotePort){
    }

    event void MidTransport.peerClosed(
        uint16_t remoteAddress,
        uint8_t localPort,
        uint8_t remotePort){

        socket_t fd = findSocket(
            remoteAddress, localPort, remotePort);

        if(fd != SOCKET_INVALID_FD){
            sockets[fd].peerClosed = TRUE;
        }
    }
}