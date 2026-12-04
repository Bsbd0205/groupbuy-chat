package com.groupbuychat.domain.chatroom.service;

import org.junit.jupiter.api.Test;
import org.springframework.data.redis.RedisConnectionFailureException;
import org.springframework.data.redis.core.RedisTemplate;
import org.springframework.data.redis.core.SetOperations;

import static org.assertj.core.api.Assertions.assertThatCode;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

class RedisChatServiceTest {

    /** Redis 장애 중에도 채팅방 입장·퇴장이 실패하지 않는지 (2026-12-03 장애 테스트에서 500 발생) */
    @Test
    @SuppressWarnings("unchecked")
    void Redis가_죽어도_참여자_캐시_갱신은_예외를_던지지_않는다() {
        RedisTemplate<String, Object> redis = mock(RedisTemplate.class);
        SetOperations<String, Object> sets = mock(SetOperations.class);
        when(redis.opsForSet()).thenReturn(sets);
        when(sets.add(anyString(), any())).thenThrow(new RedisConnectionFailureException("down"));
        when(sets.remove(anyString(), any())).thenThrow(new RedisConnectionFailureException("down"));

        RedisChatService service = new RedisChatService(redis);

        assertThatCode(() -> service.addParticipant(1L, 2L)).doesNotThrowAnyException();
        assertThatCode(() -> service.removeParticipant(1L, 2L)).doesNotThrowAnyException();
    }
}
