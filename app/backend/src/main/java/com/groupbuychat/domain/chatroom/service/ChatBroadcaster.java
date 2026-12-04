package com.groupbuychat.domain.chatroom.service;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import io.micrometer.core.instrument.MeterRegistry;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.data.redis.connection.Message;
import org.springframework.data.redis.connection.MessageListener;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.messaging.simp.SimpMessagingTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;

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
 *
 * 트랜잭션 안에서 호출되면 커밋된 뒤에 보냄. 알림을 받은 화면은 곧바로 참여자·방장
 * 정보를 다시 조회하는데, 커밋 전에 보내면 바뀌기 전 데이터를 읽음
 * (예: 내보내진 사람 목록에 여전히 '참여 중', 넘겨받은 사람 화면에 방장 버튼이 안 생김).
 * 롤백되면 보내지 않음.
 */
@Slf4j
@Component
@RequiredArgsConstructor
public class ChatBroadcaster implements MessageListener {

    public static final String CHANNEL = "chat:broadcast";

    private final StringRedisTemplate stringRedisTemplate;
    private final SimpMessagingTemplate messagingTemplate;
    private final ObjectMapper objectMapper;
    private final MeterRegistry meterRegistry;

    /** 채팅방 구독자 전체(모든 서버)에게 메시지를 보냄 (트랜잭션 중이면 커밋 후) */
    public void broadcast(Long chatRoomId, ChatMessageResponse message) {
        if (TransactionSynchronizationManager.isSynchronizationActive()) {
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override
                public void afterCommit() {
                    publish(chatRoomId, message);
                }
            });
            return;
        }
        publish(chatRoomId, message);
    }

    private void publish(Long chatRoomId, ChatMessageResponse message) {
        try {
            String json = objectMapper.writeValueAsString(new Envelope(chatRoomId, message));
            stringRedisTemplate.convertAndSend(CHANNEL, json);
            meterRegistry.counter("chat.broadcast.published", "path", "redis").increment();
        } catch (Exception e) {
            log.error("Redis 브로드캐스트 실패, 이 서버의 구독자에게만 전달: chatRoomId={}, error={}",
                    chatRoomId, e.getMessage());
            meterRegistry.counter("chat.broadcast.published", "path", "local-fallback").increment();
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
            meterRegistry.counter("chat.broadcast.received").increment();
        } catch (Exception e) {
            meterRegistry.counter("chat.broadcast.failed").increment();
            log.error("브로드캐스트 메시지 처리 실패: {}", e.getMessage());
        }
    }

    private void sendLocal(Long chatRoomId, ChatMessageResponse message) {
        messagingTemplate.convertAndSend("/topic/chatroom/" + chatRoomId, message);
    }

    record Envelope(Long chatRoomId, ChatMessageResponse message) {
    }
}
