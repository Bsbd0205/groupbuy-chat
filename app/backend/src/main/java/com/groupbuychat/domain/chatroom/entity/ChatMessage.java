package com.groupbuychat.domain.chatroom.entity;

import jakarta.persistence.*;
import lombok.*;
import org.springframework.data.annotation.CreatedDate;
import org.springframework.data.jpa.domain.support.AuditingEntityListener;

import java.time.LocalDateTime;

@Entity
@Getter
@Setter
@NoArgsConstructor
@AllArgsConstructor
@Builder
@EntityListeners(AuditingEntityListener.class)
@Table(name = "chat_message", indexes = {
        // 채팅방별 메시지 수(목록의 메시지 수)·최근 메시지 조회. 없으면 메시지 테이블 전체를 훑음
        @Index(name = "idx_chat_message_room_created", columnList = "chat_room_id, created_at")
})
public class ChatMessage {

    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(nullable = false)
    private Long chatRoomId;

    @Column(nullable = false)
    private Long senderId;

    @Column(nullable = false)
    private String senderNickname;

    @Enumerated(EnumType.STRING)
    @Column(nullable = false)
    private MessageType type;

    @Column(nullable = false, columnDefinition = "TEXT")
    private String content;

    @CreatedDate
    @Column(nullable = false, updatable = false)
    private LocalDateTime createdAt;

    /**
     * 메시지 타입
     * - TALK: 일반 채팅 메시지
     * - ENTER: 입장 메시지
     * - LEAVE: 퇴장 메시지
     * - KICK: 강퇴 메시지 (방장이 참여자를 강퇴)
     * - TRANSFER: 방장 권한 이양 메시지
     * - DELETED: 방장이 채팅방을 삭제함 (실시간 알림 전용, DB 에 저장하지 않음.
     *   type 컬럼이 MySQL enum 으로 만들어져 있으면 새 값을 저장할 수 없음)
     * - RESYNC: Redis 장애로 일부 서버에만 전달된 메시지가 있으니 최근 메시지를 다시 불러오라는 신호
     *   (실시간 전용, DB 에 저장하지 않음. ChatBroadcaster 참고)
     */
    public enum MessageType {
        TALK,      // 일반 메시지
        ENTER,     // 입장
        LEAVE,     // 퇴장
        KICK,      // 강퇴
        TRANSFER,  // 권한 이양
        DELETED,   // 채팅방 삭제 (저장 안 함)
        RESYNC     // 최근 메시지를 다시 불러오라는 신호 (저장 안 함)
    }
}