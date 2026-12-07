package com.groupbuychat.domain.chatroom.service;

import com.groupbuychat.domain.chatroom.dto.request.ChatMessageSendRequest;
import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import com.groupbuychat.domain.chatroom.entity.ChatMessage;
import com.groupbuychat.domain.chatroom.repository.ChatMessageRepository;
import com.groupbuychat.domain.chatroom.repository.ChatParticipantRepository;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.data.domain.Page;
import org.springframework.data.domain.PageRequest;
import org.springframework.data.domain.Pageable;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.List;
import java.util.stream.Collectors;

@Slf4j
@Service
@RequiredArgsConstructor
@Transactional(readOnly = true)
public class ChatMessageService {

    private final ChatMessageRepository messageRepository;
    private final ChatParticipantRepository participantRepository;
    private final RedisChatService redisChatService;
    private final ChatBroadcaster chatBroadcaster;

    /**
     * 메시지 전송 및 저장
     */
    @Transactional
    public ChatMessageResponse sendMessage(ChatMessageSendRequest request, Long senderId, String senderNickname) {
        // 채팅방 참여자인지 확인
        if (!participantRepository.existsByChatRoomIdAndMemberId(request.getChatRoomId(), senderId)) {
            throw new IllegalStateException("채팅방 참여자만 메시지를 보낼 수 있습니다.");
        }

        // 메시지 저장 (MySQL)
        ChatMessage message = ChatMessage.builder()
                .chatRoomId(request.getChatRoomId())
                .senderId(senderId)
                .senderNickname(senderNickname)
                .type(request.getType())
                .content(request.getContent())
                .build();

        ChatMessage savedMessage = messageRepository.save(message);
        ChatMessageResponse response = ChatMessageResponse.from(savedMessage);

        log.info("메시지 전송: chatRoomId={}, senderId={}, type={}",
                request.getChatRoomId(), senderId, request.getType());

        return response;
    }

    /**
     * 채팅방 메시지 이력 조회 (페이징)
     */
    public Page<ChatMessageResponse> getChatMessages(Long chatRoomId, int page, int size) {
        Pageable pageable = PageRequest.of(page, size);

        Page<ChatMessage> messages = messageRepository
                .findByChatRoomIdOrderByCreatedAtDesc(chatRoomId, pageable);

        return messages.map(ChatMessageResponse::from);
    }

    static final int MAX_RECENT = 100;

    /**
     * 채팅방 최근 메시지 조회 (최신순, 최대 100개). MySQL 에서 바로 읽음.
     *
     * 예전에는 Redis 리스트를 캐시로 먼저 읽었는데, Redis 주 서버가 바뀌는 동안(약 10초) 저장에 실패한
     * 메시지가 캐시에서 빠진 채로 남아 방에 다시 들어와도 보이지 않았음 (2026-12-05 장애 시험 E3, 방 5개에서
     * 2~6개씩 누락). 인덱스로 1ms 안쪽이라 캐시 이득보다 일관성이 중요해서 캐시를 없앰.
     */
    public List<ChatMessageResponse> getRecentMessages(Long chatRoomId, int count) {
        int size = Math.clamp(count, 1, MAX_RECENT);
        return messageRepository
                .findByChatRoomIdOrderByCreatedAtDescIdDesc(chatRoomId, PageRequest.of(0, size))
                .stream()
                .map(ChatMessageResponse::from)
                .collect(Collectors.toList());
    }

    /**
     * 입장 메시지 자동 생성 + WebSocket 브로드캐스트
     */
    @Transactional
    public ChatMessageResponse createEnterMessage(Long chatRoomId, Long memberId, String nickname) {
        ChatMessage enterMessage = ChatMessage.builder()
                .chatRoomId(chatRoomId)
                .senderId(memberId)
                .senderNickname(nickname)
                .type(ChatMessage.MessageType.ENTER)
                .content(nickname + "님이 입장하셨습니다.")
                .build();

        ChatMessage saved = messageRepository.save(enterMessage);
        ChatMessageResponse response = ChatMessageResponse.from(saved);
        redisChatService.addParticipant(chatRoomId, memberId);

        // 모든 앱 서버의 구독자에게 브로드캐스트 (Redis pub/sub 경유)
        chatBroadcaster.broadcast(chatRoomId, response);

        log.info("✅ 입장 메시지 전송 완료: chatRoomId={}, nickname={}", chatRoomId, nickname);

        return response;
    }

    /**
     * 퇴장 메시지 자동 생성 + WebSocket 브로드캐스트
     */
    @Transactional
    public ChatMessageResponse createLeaveMessage(Long chatRoomId, Long memberId, String nickname) {
        ChatMessage leaveMessage = ChatMessage.builder()
                .chatRoomId(chatRoomId)
                .senderId(memberId)
                .senderNickname(nickname)
                .type(ChatMessage.MessageType.LEAVE)
                .content(nickname + "님이 퇴장하셨습니다.")
                .build();

        ChatMessage saved = messageRepository.save(leaveMessage);
        ChatMessageResponse response = ChatMessageResponse.from(saved);
        redisChatService.removeParticipant(chatRoomId, memberId);

        // 모든 앱 서버의 구독자에게 브로드캐스트 (Redis pub/sub 경유)
        chatBroadcaster.broadcast(chatRoomId, response);

        log.info("✅ 퇴장 메시지 전송 완료: chatRoomId={}, nickname={}", chatRoomId, nickname);

        return response;
    }

    /**
     * 강퇴 메시지 생성 및 브로드캐스트
     * - DB 저장
     * - WebSocket 브로드캐스트
     */
    @Transactional
    public ChatMessageResponse createKickMessage(Long chatRoomId, Long memberId, String nickname) {
        log.info("🚫 강퇴 메시지 생성: chatRoomId={}, memberId={}, nickname={}",
                chatRoomId, memberId, nickname);

        // 1. 강퇴 메시지 생성
        ChatMessage kickMessage = ChatMessage.builder()
                .chatRoomId(chatRoomId)
                .senderId(memberId)
                .senderNickname(nickname)
                .type(ChatMessage.MessageType.KICK)
                .content(nickname + "님이 강퇴되었습니다.")
                .build();

        // 2. DB 저장
        ChatMessage saved = messageRepository.save(kickMessage);
        ChatMessageResponse response = ChatMessageResponse.from(saved);

        // 3. WebSocket 브로드캐스트 (모든 참여자에게 전송)
        chatBroadcaster.broadcast(chatRoomId, response);

        log.info("✅ 강퇴 메시지 전송 완료: chatRoomId={}, nickname={}", chatRoomId, nickname);

        return response;
    }

    /**
     * 채팅방 삭제 알림. 화면에 있는 참여자가 목록으로 돌아가도록 실시간으로만 보냄 (DB·Redis 저장 안 함)
     */
    public void broadcastRoomDeleted(Long chatRoomId, String creatorNickname) {
        chatBroadcaster.broadcast(chatRoomId, ChatMessageResponse.builder()
                .chatRoomId(chatRoomId)
                .senderNickname(creatorNickname)
                .type(ChatMessage.MessageType.DELETED)
                .content("방장이 채팅방을 삭제했습니다.")
                .createdAt(java.time.LocalDateTime.now())
                .build());
    }

    /**
     * 권한 이양 메시지 생성 및 브로드캐스트 (신규 추가)
     */
    @Transactional
    public ChatMessageResponse createTransferMessage(
            Long chatRoomId,
            String formerCreatorNickname,
            String newCreatorNickname) {

        log.info("권한 이양 메시지 생성: chatRoomId={}, {} → {}",
                chatRoomId, formerCreatorNickname, newCreatorNickname);

        // 1. 권한 이양 메시지 생성
        ChatMessage transferMessage = ChatMessage.builder()
                .chatRoomId(chatRoomId)
                .senderId(0L) // 시스템 메시지
                .senderNickname("시스템")
                .type(ChatMessage.MessageType.TRANSFER)
                .content(String.format("방장 권한이 %s님에서 %s님으로 이양되었습니다.",
                        formerCreatorNickname, newCreatorNickname))
                .build();

        // 2. DB 저장
        ChatMessage saved = messageRepository.save(transferMessage);
        ChatMessageResponse response = ChatMessageResponse.from(saved);

        // 3. WebSocket 브로드캐스트
        chatBroadcaster.broadcast(chatRoomId, response);

        log.info("✅ 권한 이양 메시지 전송 완료: chatRoomId={}", chatRoomId);

        return response;
    }
}