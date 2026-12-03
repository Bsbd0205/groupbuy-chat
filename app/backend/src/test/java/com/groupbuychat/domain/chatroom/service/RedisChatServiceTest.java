package com.groupbuychat.domain.chatroom.service;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.datatype.jsr310.JavaTimeModule;
import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import org.junit.jupiter.api.Test;
import org.springframework.data.redis.RedisConnectionFailureException;
import org.springframework.data.redis.core.ListOperations;
import org.springframework.data.redis.core.RedisTemplate;
import org.springframework.data.redis.core.SetOperations;

import java.time.LocalDateTime;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

class RedisChatServiceTest {

    private final ObjectMapper objectMapper = new ObjectMapper().registerModule(new JavaTimeModule());

    /** Redis 장애 중에도 채팅방 입장·퇴장이 실패하지 않는지 (2026-12-03 장애 테스트에서 500 발생) */
    @Test
    @SuppressWarnings("unchecked")
    void Redis가_죽어도_참여자_캐시_갱신은_예외를_던지지_않는다() {
        RedisTemplate<String, Object> redis = mock(RedisTemplate.class);
        SetOperations<String, Object> sets = mock(SetOperations.class);
        when(redis.opsForSet()).thenReturn(sets);
        when(sets.add(anyString(), any())).thenThrow(new RedisConnectionFailureException("down"));
        when(sets.remove(anyString(), any())).thenThrow(new RedisConnectionFailureException("down"));

        RedisChatService service = new RedisChatService(redis, objectMapper);

        assertThatCode(() -> service.addParticipant(1L, 2L)).doesNotThrowAnyException();
        assertThatCode(() -> service.removeParticipant(1L, 2L)).doesNotThrowAnyException();
    }

    /** Redis 에서 Map 으로 읽힌 메시지도 변환되고 중복은 한 번만 남는지 (예전에는 전부 버려져 캐시 미적중) */
    @Test
    @SuppressWarnings("unchecked")
    void 캐시에서_읽은_Map을_메시지로_변환하고_중복을_제거한다() {
        RedisTemplate<String, Object> redis = mock(RedisTemplate.class);
        ListOperations<String, Object> lists = mock(ListOperations.class);
        when(redis.opsForList()).thenReturn(lists);
        Map<String, Object> newest = stored(2L, "두 번째", "2026-12-03T10:00:02");
        Map<String, Object> older = stored(1L, "첫 번째", "2026-12-03T10:00:01");
        when(lists.range(anyString(), anyLong(), anyLong()))
                .thenReturn(List.of(newest, older, new LinkedHashMap<>(older)));

        List<ChatMessageResponse> result = new RedisChatService(redis, objectMapper).getRecentMessages(1L, 50);

        assertThat(result).extracting(ChatMessageResponse::getId).containsExactly(2L, 1L);
        assertThat(result.get(0).getContent()).isEqualTo("두 번째");
        assertThat(result.get(0).getCreatedAt()).isEqualTo(LocalDateTime.of(2026, 12, 3, 10, 0, 2));
    }

    private static Map<String, Object> stored(Long id, String content, String createdAt) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", id.intValue()); // Redis 에서 읽으면 작은 숫자는 Integer 로 옴
        m.put("chatRoomId", 1);
        m.put("senderId", 4);
        m.put("senderNickname", "guest");
        m.put("type", "TALK");
        m.put("content", content);
        m.put("createdAt", createdAt);
        return m;
    }
}
