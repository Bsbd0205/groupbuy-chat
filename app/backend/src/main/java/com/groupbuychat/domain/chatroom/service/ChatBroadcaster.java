package com.groupbuychat.domain.chatroom.service;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.data.redis.connection.Message;
import org.springframework.data.redis.connection.MessageListener;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.messaging.simp.SimpMessagingTemplate;
import org.springframework.stereotype.Component;

import java.nio.charset.StandardCharsets;

/**
 * 채팅방 브로드캐스트를 앱 서버 여러 대에 퍼뜨림.
 *
 * Spring 의 SimpleBroker 는 서버 메모리 안에서만 동작해서, 앱 서버가 2대면
 * 다른 서버에 연결된 사용자는 메시지를 받지 못함. 그래서 메시지를 Redis 채널에
 * 발행하고, 모든 서버가 그 채널을 구독해 자기 서버의 STOMP 구독자에게 전달함.
 *
 *   보낸 서버 → Redis PUBLISH chat:broadcast → 모든 서버 onMessage → /topic/chatroom/{id}
 *
 * Redis 발행이 실패하면 최소한 같은 서버의 사용자에게는 전달되도록 직접 보냄.
 */
@Slf4j
@Component
@RequiredArgsConstructor
public class ChatBroadcaster implements MessageListener {

    public static final String CHANNEL = "chat:broadcast";

    private final StringRedisTemplate stringRedisTemplate;
    private final SimpMessagingTemplate messagingTemplate;
    private final ObjectMapper objectMapper;

    /** 채팅방 구독자 전체(모든 서버)에게 메시지를 보냄 */
    public void broadcast(Long chatRoomId, ChatMessageResponse message) {
        try {
            String json = objectMapper.writeValueAsString(new Envelope(chatRoomId, message));
            stringRedisTemplate.convertAndSend(CHANNEL, json);
        } catch (Exception e) {
            log.error("Redis 브로드캐스트 실패, 이 서버의 구독자에게만 전달: chatRoomId={}, error={}",
                    chatRoomId, e.getMessage());
            sendLocal(chatRoomId, message);
        }
    }

    /** Redis 채널에서 받은 메시지를 이 서버의 STOMP 구독자에게 전달 */
    @Override
    public void onMessage(Message message, byte[] pattern) {
        try {
            Envelope envelope = objectMapper.readValue(
                    new String(message.getBody(), StandardCharsets.UTF_8), Envelope.class);
            sendLocal(envelope.chatRoomId(), envelope.message());
        } catch (Exception e) {
            log.error("브로드캐스트 메시지 처리 실패: {}", e.getMessage());
        }
    }

    private void sendLocal(Long chatRoomId, ChatMessageResponse message) {
        messagingTemplate.convertAndSend("/topic/chatroom/" + chatRoomId, message);
    }

    record Envelope(Long chatRoomId, ChatMessageResponse message) {
    }
}
