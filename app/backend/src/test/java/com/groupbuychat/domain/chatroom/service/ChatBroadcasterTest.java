package com.groupbuychat.domain.chatroom.service;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.SerializationFeature;
import com.fasterxml.jackson.datatype.jsr310.JavaTimeModule;
import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import com.groupbuychat.domain.chatroom.entity.ChatMessage.MessageType;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.data.redis.RedisConnectionFailureException;
import org.springframework.data.redis.connection.DefaultMessage;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.messaging.simp.SimpMessagingTemplate;

import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import java.nio.charset.StandardCharsets;
import java.time.LocalDateTime;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class ChatBroadcasterTest {

    private StringRedisTemplate redis;
    private SimpMessagingTemplate stomp;
    private ChatBroadcaster broadcaster;

    private final ChatMessageResponse message = ChatMessageResponse.builder()
            .id(7L).chatRoomId(3L).senderId(1L).senderNickname("host")
            .type(MessageType.TALK).content("안녕하세요")
            .createdAt(LocalDateTime.of(2026, 12, 3, 10, 0))
            .build();

    @BeforeEach
    void setUp() {
        redis = mock(StringRedisTemplate.class);
        stomp = mock(SimpMessagingTemplate.class);
        ObjectMapper objectMapper = new ObjectMapper()
                .registerModule(new JavaTimeModule())
                .disable(SerializationFeature.WRITE_DATES_AS_TIMESTAMPS);
        broadcaster = new ChatBroadcaster(redis, stomp, objectMapper, new SimpleMeterRegistry());
    }

    @Test
    void 브로드캐스트는_Redis_채널로만_발행하고_직접_보내지_않는다() {
        broadcaster.broadcast(3L, message);

        verify(redis).convertAndSend(eq(ChatBroadcaster.CHANNEL), anyString());
        verify(stomp, never()).convertAndSend(anyString(), any(Object.class));
    }

    @Test
    void Redis에서_받은_메시지를_해당_채팅방_구독자에게_전달한다() {
        ArgumentCaptor<String> published = ArgumentCaptor.forClass(String.class);
        broadcaster.broadcast(3L, message);
        verify(redis).convertAndSend(eq(ChatBroadcaster.CHANNEL), published.capture());

        // 다른 서버가 같은 채널에서 받은 상황
        broadcaster.onMessage(new DefaultMessage(
                ChatBroadcaster.CHANNEL.getBytes(StandardCharsets.UTF_8),
                published.getValue().getBytes(StandardCharsets.UTF_8)), null);

        ArgumentCaptor<ChatMessageResponse> sent = ArgumentCaptor.forClass(ChatMessageResponse.class);
        verify(stomp).convertAndSend(eq("/topic/chatroom/3"), sent.capture());
        assertThat(sent.getValue().getId()).isEqualTo(7L);
        assertThat(sent.getValue().getContent()).isEqualTo("안녕하세요");
        assertThat(sent.getValue().getCreatedAt()).isEqualTo(message.getCreatedAt());
    }

    @Test
    void Redis_발행이_실패하면_이_서버의_구독자에게라도_전달한다() {
        when(redis.convertAndSend(anyString(), anyString()))
                .thenThrow(new RedisConnectionFailureException("down"));

        broadcaster.broadcast(3L, message);

        verify(stomp).convertAndSend("/topic/chatroom/3", message);
    }

    /** Redis 전환 중 이 서버에만 전달된 메시지가 있으면, 복구 뒤 그 방에 RESYNC 를 한 번 발행 (2026-12-05 E3) */
    @Test
    void Redis가_돌아오면_놓친_방에_RESYNC를_한_번_발행한다() throws Exception {
        when(redis.convertAndSend(anyString(), anyString()))
                .thenThrow(new RedisConnectionFailureException("down"))  // 메시지 발행 실패
                .thenThrow(new RedisConnectionFailureException("down"))  // 첫 재시도: 아직 장애
                .thenReturn(2L);                                          // 복구
        broadcaster.broadcast(3L, message);

        broadcaster.resyncMissedRooms();
        broadcaster.resyncMissedRooms();
        broadcaster.resyncMissedRooms(); // 이미 보냈으므로 더 발행하지 않음

        ArgumentCaptor<String> published = ArgumentCaptor.forClass(String.class);
        verify(redis, times(3)).convertAndSend(eq(ChatBroadcaster.CHANNEL), published.capture());
        String resync = published.getAllValues().get(2);
        assertThat(resync).contains("\"type\":\"RESYNC\"").contains("\"chatRoomId\":3");
    }

    @Test
    void 정상일_때는_RESYNC를_보내지_않는다() {
        broadcaster.broadcast(3L, message);
        broadcaster.resyncMissedRooms();

        verify(redis, times(1)).convertAndSend(eq(ChatBroadcaster.CHANNEL), anyString());
    }

    /** 트랜잭션 안에서는 커밋 뒤에 발행, 롤백되면 발행하지 않음 (커밋 전 알림으로 화면이 이전 데이터를 읽던 문제) */
    @Test
    void inside_transaction_publishes_only_after_commit() {
        TransactionSynchronizationManager.initSynchronization();
        try {
            broadcaster.broadcast(3L, message);
            verify(redis, never()).convertAndSend(anyString(), anyString());

            TransactionSynchronizationManager.getSynchronizations().forEach(TransactionSynchronization::afterCommit);
            verify(redis).convertAndSend(eq(ChatBroadcaster.CHANNEL), anyString());
        } finally {
            TransactionSynchronizationManager.clearSynchronization();
        }
    }

    @Test
    void rolled_back_transaction_does_not_publish() {
        TransactionSynchronizationManager.initSynchronization();
        try {
            broadcaster.broadcast(3L, message);
            TransactionSynchronizationManager.getSynchronizations()
                    .forEach(sync -> sync.afterCompletion(TransactionSynchronization.STATUS_ROLLED_BACK));
            verify(redis, never()).convertAndSend(anyString(), anyString());
        } finally {
            TransactionSynchronizationManager.clearSynchronization();
        }
    }
}
