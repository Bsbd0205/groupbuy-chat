package com.groupbuychat.domain.chatroom.service;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.data.redis.core.RedisTemplate;
import org.springframework.stereotype.Service;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.TimeUnit;

@Slf4j
@Service
@RequiredArgsConstructor
public class RedisChatService {

    private final RedisTemplate<String, Object> redisTemplate;
    private final ObjectMapper objectMapper;

    private static final String CHAT_ROOM_PREFIX = "chatroom:";
    private static final String MESSAGE_KEY_SUFFIX = ":messages";
    private static final long MESSAGE_EXPIRE_TIME = 24; // 24시간

    /**
     * 채팅방 삭제 시 캐시 정리. 실패해도 메시지 캐시는 TTL(24시간)로 사라지므로 로그만 남김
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
     * Redis에 메시지 저장 (최근 100개만 유지)
     */
    public void saveMessage(Long chatRoomId, ChatMessageResponse message) {
        String key = CHAT_ROOM_PREFIX + chatRoomId + MESSAGE_KEY_SUFFIX;

        try {
            // List의 왼쪽에 추가 (최신 메시지가 앞에 오도록)
            redisTemplate.opsForList().leftPush(key, message);

            // 최근 100개만 유지 (0~99번째만 남기고 나머지 삭제)
            redisTemplate.opsForList().trim(key, 0, 99);

            // 24시간 후 자동 삭제
            redisTemplate.expire(key, MESSAGE_EXPIRE_TIME, TimeUnit.HOURS);

            log.info("Redis에 메시지 저장: chatRoomId={}, messageId={}", chatRoomId, message.getId());
        } catch (Exception e) {
            log.error("Redis 메시지 저장 실패: {}", e.getMessage());
        }
    }

    /**
     * Redis에서 최근 메시지 조회
     */
    public List<ChatMessageResponse> getRecentMessages(Long chatRoomId, int count) {
        String key = CHAT_ROOM_PREFIX + chatRoomId + MESSAGE_KEY_SUFFIX;

        try {
            List<Object> messages = redisTemplate.opsForList().range(key, 0, count - 1);

            if (messages == null || messages.isEmpty()) {
                return new ArrayList<>();
            }

            // 저장된 JSON 에 타입 정보(@class)가 없어 Map 으로 읽힘. 예전에는 instanceof 로 걸러서
            // 전부 버려졌고 캐시가 한 번도 적중하지 않았음 (2026-12-03 확인). DTO 로 변환해서 사용.
            // 그동안 DB 대체 경로가 같은 메시지를 반복 저장해 중복이 있을 수 있어 id 로 한 번만 남김
            Map<Long, ChatMessageResponse> unique = new LinkedHashMap<>();
            for (Object obj : messages) {
                ChatMessageResponse m = obj instanceof ChatMessageResponse r
                        ? r : objectMapper.convertValue(obj, ChatMessageResponse.class);
                unique.putIfAbsent(m.getId(), m);
            }
            return new ArrayList<>(unique.values());

        } catch (Exception e) {
            log.error("Redis 메시지 조회 실패: {}", e.getMessage());
            return new ArrayList<>();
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