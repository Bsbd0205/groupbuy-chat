package com.groupbuychat.domain.chatroom.service;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import com.groupbuychat.domain.chatroom.entity.ChatMessage.MessageType;
import io.micrometer.core.instrument.MeterRegistry;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.data.redis.connection.Message;
import org.springframework.data.redis.connection.MessageListener;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.messaging.simp.SimpMessagingTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import java.nio.charset.StandardCharsets;
import java.time.LocalDateTime;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 채팅방 브로드캐스트를 앱 서버 여러 대에 퍼뜨림.
 *
 * Spring 의 SimpleBroker 는 서버 메모리 안에서만 동작해서, 앱 서버가 2대면
 * 다른 서버에 연결된 사용자는 메시지를 받지 못함. 그래서 메시지를 Redis 채널에
 * 발행하고, 모든 서버가 그 채널을 구독해 자기 서버의 STOMP 구독자에게 전달함.
 *
 *   보낸 서버 → Redis PUBLISH chat:broadcast → 모든 서버 onMessage → /topic/chatroom/{id}
 *
 * Redis 발행이 실패하면 최소한 같은 서버의 사용자에게는 전달되도록 직접 보냄. 이때 다른 서버 사용자는
 * 그 메시지를 받지 못하므로 방 번호를 기억해 두었다가, Redis 가 돌아오면(주 서버 전환 약 10초) 그 방에
 * RESYNC 신호를 발행함. 받은 화면은 최근 메시지를 DB 에서 다시 불러와 빠진 메시지를 채움
 * (2026-12-05 장애 시험 E3 에서 전환 중 메시지가 다른 서버 사용자에게 전달되지 않는 것을 확인).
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

    /** Redis 발행에 실패해 이 서버 구독자에게만 전달한 메시지가 있는 방. Redis 가 돌아오면 RESYNC 를 보냄 */
    private final Set<Long> roomsToResync = ConcurrentHashMap.newKeySet();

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
            roomsToResync.add(chatRoomId);
        }
    }

    /** Redis 가 돌아오면 놓친 메시지가 있는 방에 RESYNC 를 발행 (2초마다 시도, 성공한 방만 지움) */
    @Scheduled(fixedDelay = 2000)
    public void resyncMissedRooms() {
        for (Long chatRoomId : roomsToResync) {
            ChatMessageResponse signal = ChatMessageResponse.builder()
                    .chatRoomId(chatRoomId).type(MessageType.RESYNC).content("").createdAt(LocalDateTime.now())
                    .build();
            try {
                stringRedisTemplate.convertAndSend(CHANNEL, objectMapper.writeValueAsString(new Envelope(chatRoomId, signal)));
                roomsToResync.remove(chatRoomId);
                meterRegistry.counter("chat.broadcast.resync").increment();
                log.info("Redis 복구, 최근 메시지 재동기화 신호 발행: chatRoomId={}", chatRoomId);
            } catch (Exception e) {
                return; // 아직 Redis 장애 중. 다음 주기에 다시 시도
            }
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
