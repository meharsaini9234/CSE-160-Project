#include "../../includes/socket.h"
#include <string.h>

module SocketP {
    provides interface Transport;
    uses interface MidTransport;
}

implementation {

    socket_descriptor_t sockets[MAX_NUM_OF_SOCKETS + 1];

    bool validFd(socket_t fd) {
        return fd > 0 &&
               fd <= MAX_NUM_OF_SOCKETS &&
               sockets[fd].state != SOCK_FREE;
    }

    bool portInUse(uint8_t port) {
        uint8_t i;

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++) {
            if(sockets[i].state != SOCK_FREE &&
               sockets[i].state != SOCK_ALLOCATED &&
               sockets[i].localPort == port) {
                return TRUE;
            }
        }

        return FALSE;
    }

    socket_t findSocket(uint16_t remoteAddress,
                    uint8_t localPort,
                    uint8_t remotePort) {
        uint8_t i;

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++) {
            if(sockets[i].state != SOCK_FREE &&
                sockets[i].localPort == localPort &&
                sockets[i].remoteAddress == remoteAddress &&
                sockets[i].remotePort == remotePort) {

                return i;
            }
        }

        return SOCKET_INVALID_FD;
    }

    command int16_t Transport.socket() {
        uint8_t i;

        for(i = 1; i <= MAX_NUM_OF_SOCKETS; i++) {
            if(sockets[i].state == SOCK_FREE) {
                memset(&sockets[i], 0,
                   sizeof(socket_descriptor_t));
                sockets[i].state = SOCK_ALLOCATED;
                 return i;
        }
    }

    return SOCKET_ERR_NO_RESOURCES;
}

    command int16_t Transport.bind(socket_t fd,
                               socket_addr_t* addr) {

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

        return SUCCESS;
    }

    command int16_t Transport.listen(socket_t fd,
                                 uint8_t backlog) {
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

}