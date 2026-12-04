package com.groupbuychat.domain.chatroom.service;

import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.data.redis.core.RedisTemplate;
import org.springframework.stereotype.Service;

import java.util.List;
import java.util.Set;

@Slf4j
@Service
@RequiredArgsConstructor
public class RedisChatService {

    private final RedisTemplate<String, Object> redisTemplate;

    private static final String CHAT_ROOM_PREFIX = "chatroom:";
    // 예전 최근 메시지 캐시 키. 캐시는 없앴고(ChatMessageService.getRecentMessages 참고), 남은 키를 방 삭제 때 지우려고 둠
    private static final String MESSAGE_KEY_SUFFIX = ":messages";

    /**
     * 채팅방 삭제 시 Redis 키 정리. 실패해도 동작에는 영향이 없어 로그만 남김
     */
    public void deleteRoom(Long chatRoomId) {
        try {
            redisTemplate.delete(List.of(
                    CHAT_ROOM_PREFIX + chatRoomId + MESSAGE_KEY_SUFFIX,
                    CHAT_ROOM_PREFIX + chatRoomId + ":participants"));
        } catch (Exception e) {
            log.warn("Redis 채팅방 캐시 삭제 실패 (무시): chatRoomId={}, {}", chatRoomId, e.getMessage());
        }
    }

    /**
     * 채팅방 참여자 추가 (Redis Set 사용)
     */
    public void addParticipant(Long chatRoomId, Long memberId) {
        String key = CHAT_ROOM_PREFIX + chatRoomId + ":participants";
        // 접속자 표시용 캐시라 실패해도 입장·퇴장 자체는 계속 진행 (Redis 장애 시 500 방지)
        try {
            redisTemplate.opsForSet().add(key, memberId);
        } catch (Exception e) {
            log.warn("Redis 참여자 추가 실패: chatRoomId={}, memberId={}, error={}", chatRoomId, memberId, e.getMessage());
        }
    }

    /**
     * 채팅방 참여자 제거
     */
    public void removeParticipant(Long chatRoomId, Long memberId) {
        String key = CHAT_ROOM_PREFIX + chatRoomId + ":participants";
        // 접속자 표시용 캐시라 실패해도 입장·퇴장 자체는 계속 진행 (Redis 장애 시 500 방지)
        try {
            redisTemplate.opsForSet().remove(key, memberId);
        } catch (Exception e) {
            log.warn("Redis 참여자 제거 실패: chatRoomId={}, memberId={}, error={}", chatRoomId, memberId, e.getMessage());
        }
    }

    /**
     * 채팅방 현재 접속자 수 조회
     */
    public Long getParticipantCount(Long chatRoomId) {
        String key = CHAT_ROOM_PREFIX + chatRoomId + ":participants";
        return redisTemplate.opsForSet().size(key);
    }

    /**
     * 채팅방의 모든 접속자 조회
     */
    public Set<Object> getParticipants(Long chatRoomId) {
        String key = CHAT_ROOM_PREFIX + chatRoomId + ":participants";
        return redisTemplate.opsForSet().members(key);
    }
}