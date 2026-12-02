#include "../../includes/packet.h"
#include "../../includes/socket.h"

interface Transport {

    command int16_t socket();

    command int16_t bind(socket_t fd, socket_addr_t* addr);

    command int16_t accept(socket_t fd);

    command int16_t write(socket_t fd, uint8_t* buff, uint16_t bufflen);

    command error_t receive(pack* package);

    command int16_t read(socket_t fd, uint8_t* buff, uint16_t bufflen);

    command int16_t connect(socket_t fd, socket_addr_t* addr);

    command int16_t close(socket_t fd);

    command error_t release(socket_t fd);

    command int16_t listen(socket_t fd, uint8_t backlog);

    command int16_t status(socket_t fd);
}