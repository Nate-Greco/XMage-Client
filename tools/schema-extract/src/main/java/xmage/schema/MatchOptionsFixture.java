package xmage.schema;

import mage.constants.MatchBufferTime;
import mage.constants.MatchTimeLimit;
import mage.constants.MultiplayerAttackOption;
import mage.constants.RangeOfInfluence;
import mage.constants.SkillLevel;
import mage.game.match.MatchOptions;
import mage.game.mulligan.MulliganType;
import mage.players.PlayerType;

import java.io.ObjectOutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Collections;
import java.util.LinkedHashSet;

/**
 * Emits the pinned stock NewTableDialog MatchOptions payload using the real
 * XMage classes. Rust CI compares its serializer byte-for-byte with this JDK
 * ObjectOutputStream fixture.
 */
public final class MatchOptionsFixture {
    private MatchOptionsFixture() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 1) {
            throw new IllegalArgumentException("usage: MatchOptionsFixture <output-file>");
        }

        MatchOptions options = new MatchOptions("CI MatchOptions Fixture", "Two Player Duel", false);
        options.getPlayerTypes().add(PlayerType.HUMAN);
        options.getPlayerTypes().add(PlayerType.HUMAN);
        options.setDeckType("Constructed - Freeform");
        options.setMatchTimeLimit(MatchTimeLimit.MIN__25);
        options.setMatchBufferTime(MatchBufferTime.NONE);
        options.setAttackOption(MultiplayerAttackOption.MULTIPLE);
        options.setSkillLevel(SkillLevel.CASUAL);
        options.setRange(RangeOfInfluence.ALL);
        options.setWinsNeeded(2);
        options.setRollbackTurnsAllowed(true);
        options.setSpectatorsAllowed(true);
        options.setRated(false);
        options.setPassword("");
        options.setQuitRatio(100);
        options.setMinimumRating(0);
        options.setEdhPowerLevel(0);
        options.setBannedUsers(new LinkedHashSet<>());
        options.setLimited(false);
        options.setFreeMulligans(0);
        options.setMullgianType(MulliganType.GAME_DEFAULT);
        options.setCustomStartLifeEnabled(false);
        options.setCustomStartLife(20);
        options.setCustomStartHandSizeEnabled(false);
        options.setCustomStartHandSize(7);
        options.setPlaneChase(false);
        options.setPerPlayerEmblemCards(Collections.emptySet());
        options.setGlobalEmblemCards(Collections.emptySet());

        try (ObjectOutputStream output = new ObjectOutputStream(Files.newOutputStream(Path.of(args[0])))) {
            output.writeObject(options);
        }
    }
}
